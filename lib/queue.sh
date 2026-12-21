# shellcheck shell=bash
# Cola de jobs en disco (docs/design.md §7–§8). Sin base de datos: un archivo por job
# y `mv` atómico entre pending/ → running/ → done/. Los slots los serializa flock.

if [[ -n ${_RELAY_QUEUE_LOADED:-} ]]; then return 0; fi
_RELAY_QUEUE_LOADED=1

JOB_KEYS=(JOB_ID TYPE WORKSPACE TICKET BRANCH AGENT DOCS_URL REPO_URLS ROUND PR RESUME_SESSION RESTORE ORIGIN CREATED_AT)
JOB_TYPES=(implement resume review fix followup)
# Valores admitidos: sin espacios, comillas ni metacaracteres de shell.
JOB_VALUE_RE='^[A-Za-z0-9._:/@+=,~_-]*$'

declare -gA JOB=()

queue_dir() { printf '%s/queue' "$(relay_state_dir)"; }
job_dir() { printf '%s/jobs/%s' "$(relay_state_dir)" "$1"; }

queue_init() {
  local q
  q=$(queue_dir)
  mkdir -p "$q/pending" "$q/running" "$q/done" "$(relay_state_dir)/locks" "$(relay_state_dir)/jobs"
}

_job_key_known() {
  local k
  for k in "${JOB_KEYS[@]}"; do [[ $k == "$1" ]] && return 0; done
  return 1
}

# job_read <archivo> → llena JOB.
job_read() {
  local file=$1 line key
  JOB=()
  [[ -r $file ]] || return 1
  while IFS= read -r line || [[ -n $line ]]; do
    [[ $line =~ ^([A-Z_]+)=(.*)$ ]] || continue
    key=${BASH_REMATCH[1]}
    _job_key_known "$key" || continue
    _config_parse_value "${BASH_REMATCH[2]}" || continue
    JOB[$key]=$REPLY
  done <"$file"
  [[ -n ${JOB[JOB_ID]:-} ]]
}

job_write() { # <archivo> — escribe JOB de forma atómica
  local file=$1 tmp k
  tmp="$(dirname "$file")/.tmp-$$-$RANDOM"
  {
    for k in "${JOB_KEYS[@]}"; do
      if [[ -n ${JOB[$k]+x} ]]; then printf '%s="%s"\n' "$k" "${JOB[$k]}"; fi
    done
  } >"$tmp"
  mv "$tmp" "$file"
}

# queue_enqueue <tipo> [CLAVE=valor…] → imprime JOB_ID.
queue_enqueue() {
  local type=$1 kv key val t ok=0
  shift
  for t in "${JOB_TYPES[@]}"; do [[ $t == "$type" ]] && ok=1; done
  ((ok)) || die "tipo de job inválido: '$type' (válidos: ${JOB_TYPES[*]})"
  queue_init
  JOB=()
  for kv in "$@"; do
    [[ $kv == *=* ]] || die "argumento inválido '$kv' (se espera CLAVE=valor)"
    key=${kv%%=*}
    val=${kv#*=}
    _job_key_known "$key" || die "clave de job desconocida: $key"
    [[ $key != JOB_ID && $key != CREATED_AT && $key != TYPE ]] || die "$key la asigna relay"
    [[ $val =~ $JOB_VALUE_RE ]] || die "valor inválido para $key: '$val'"
    JOB[$key]=$val
  done
  [[ -n ${JOB[TICKET]:-} ]] || die "falta TICKET"
  ticket_valid "${JOB[TICKET]}" || die "ticket inválido: ${JOB[TICKET]}"
  [[ -n ${JOB[WORKSPACE]:-} && ${JOB[WORKSPACE]} =~ ^[A-Za-z0-9._-]+$ ]] || die "WORKSPACE inválido o faltante"
  JOB[TYPE]=$type
  JOB[CREATED_AT]=$(date -u +%Y%m%dT%H%M%SZ)
  JOB[JOB_ID]="j${JOB[CREATED_AT]}-$(printf '%04x' $((RANDOM % 65536)))"
  job_write "$(queue_dir)/pending/${JOB[CREATED_AT]}-${JOB[JOB_ID]}.job"
  printf '%s\n' "${JOB[JOB_ID]}"
}

# Tickets con un job en running/.
_queue_running_tickets() {
  local f
  for f in "$(queue_dir)"/running/*.job; do
    [[ -f $f ]] || continue
    job_read "$f" && printf '%s\n' "${JOB[TICKET]}"
  done
}

# queue_claim → mueve el job pendiente más viejo (cuyo ticket no esté corriendo) a running/
# e imprime su ruta. Falla si no hay ninguno. El worker lo llama bajo locks/claim.lock para
# que dos slots no tomen dos jobs del mismo ticket; el mv atómico cubre el resto.
queue_claim() {
  local f dst busy
  busy=$(_queue_running_tickets)
  for f in "$(queue_dir)"/pending/*.job; do
    [[ -f $f ]] || continue
    job_read "$f" || continue
    if grep -qxF "${JOB[TICKET]}" <<<"$busy"; then continue; fi
    dst="$(queue_dir)/running/${JOB[JOB_ID]}.job"
    # Si otro slot lo tomó primero, el origen ya no existe y mv falla.
    if mv "$f" "$dst" 2>/dev/null; then
      printf '%s\n' "$dst"
      return 0
    fi
  done
  return 1
}

# queue_complete <job_id> <estado> — running/ → done/ y registra el estado final.
queue_complete() {
  local id=$1 status=$2 src
  src="$(queue_dir)/running/$id.job"
  mkdir -p "$(job_dir "$id")"
  printf '%s\n' "$status" >"$(job_dir "$id")/result"
  if [[ -f $src ]]; then mv "$src" "$(queue_dir)/done/$id.job"; fi
}

# Estado escrito por el agente vía `relay finish` (finished|parked|failed) o vacío.
job_agent_status() {
  local f
  f="$(job_dir "$1")/status"
  if [[ -f $f ]]; then head -n 1 "$f"; fi
}

# job_runner_state <job_id> → alive | dead | unknown: ¿sigue vivo el proceso del worker que
# corre el job? (jobs/<id>/runner lo escribe job_run). unknown = el job no lo registró.
job_runner_state() {
  local f
  f="$(job_dir "$1")/runner"
  if [[ ! -s $f ]]; then echo unknown; return 0; fi
  if proc_alive "$(head -n 1 "$f")"; then echo alive; else echo dead; fi
}

# queue_stale_running → JOB_ID de los jobs en running/ cuyo worker ya no existe.
queue_stale_running() {
  local f id
  for f in "$(queue_dir)"/running/*.job; do
    [[ -f $f ]] || continue
    id=$(basename "$f" .job)
    if [[ $(job_runner_state "$id") == dead ]]; then printf '%s\n' "$id"; fi
  done
}

job_log() { # <job_id> <mensaje>
  local d
  d=$(job_dir "$1")
  mkdir -p "$d"
  printf '%s %s\n' "$(date -u +%H:%M:%S)" "$2" >>"$d/log"
  relay_log "job $1: $2"
}

# queue_list [workspace] → TSV: ESTADO ID TIPO TICKET RAMA AGENTE (sin encabezado)
queue_list() {
  local ws=${1:-} state f
  for state in running pending; do
    for f in "$(queue_dir)/$state"/*.job; do
      [[ -f $f ]] || continue
      job_read "$f" || continue
      if [[ -n $ws && ${JOB[WORKSPACE]:-} != "$ws" && ${JOB[WORKSPACE]//[^A-Za-z0-9_]/_} != "$ws" ]]; then continue; fi
      printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$state" "${JOB[JOB_ID]}" "${JOB[TYPE]}" "${JOB[TICKET]}" \
        "${JOB[BRANCH]:--}" "${JOB[AGENT]:--}"
    done
  done
}
