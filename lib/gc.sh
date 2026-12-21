# shellcheck shell=bash
# Limpieza del estado runtime (§7): rotación de relay.log y retención de jobs terminados,
# reviews cerrados, handovers y notificaciones viejas. Nunca toca jobs en curso o pendientes,
# ni reviews abiertos, ni worktrees (eso es de relay sync, que mira git y los PRs).

if [[ -n ${_RELAY_GC_LOADED:-} ]]; then return 0; fi
_RELAY_GC_LOADED=1

JOB_ID_RE='^j[0-9TZ]+-[0-9a-f]{4}$'

# gc_run [--dry-run] — imprime en stdout una línea por cosa borrada o rotada.
gc_run() {
  local dry=0 st days cutoff lock='' fl
  if [[ ${1:-} == --dry-run ]]; then dry=1; fi
  days=$(cfg_int RETENTION_DAYS)
  st=$(relay_state_dir)
  [[ -d $st ]] || return 0
  cutoff=$(($(date +%s) - days * 86400))
  # una sola limpieza a la vez (sin flock, en la máquina local, se corre igual)
  fl=${FLOCK_BIN:-${RELAY_FLOCK_BIN:-flock}}
  if has_cmd "$fl"; then
    mkdir -p "$st/locks"
    exec {lock}>"$st/locks/gc.lock"
    if ! "$fl" -n "$lock"; then
      exec {lock}>&-
      return 0
    fi
  fi
  _gc_log "$st/logs/relay.log" "$(cfg_int LOG_MAX_KB)" "$(cfg_int LOG_KEEP)" "$dry"
  _gc_jobs "$st" "$cutoff" "$dry"
  _gc_reviews "$st" "$cutoff" "$dry"
  _gc_old_files "$dry" "$cutoff" handover "$st"/handover/*.req "$st"/handover/*.done
  _gc_old_files "$dry" "$cutoff" "notificación sin enviar" "$st"/notify/*.json
  if ((!dry)); then date +%s >"$st/gc.stamp"; fi
  if [[ -n $lock ]]; then exec {lock}>&-; fi
  return 0
}

# gc_maybe — gc_run si la última limpieza fue hace más de un día. Silencioso: deja el
# resumen en relay.log. Lo llaman el poll del nodo remoto y relay sync.
gc_maybe() {
  local f last out
  f="$(relay_state_dir)/gc.stamp"
  last=$(cat "$f" 2>/dev/null || true)
  if [[ $last =~ ^[0-9]+$ ]] && (($(date +%s) - last < 86400)); then return 0; fi
  out=$(gc_run 2>&1) || true
  if [[ -n $out ]]; then
    relay_log "gc: $(paste -sd ';' - <<<"$out" | sed 's/;/; /g')"
  else
    relay_log "gc: nada para limpiar"
  fi
}

_gc_rm() { # <dry> <descripción> <rutas…>
  local dry=$1 what=$2
  shift 2
  if ((dry)); then
    printf 'se borraría: %s\n' "$what"
  else
    rm -rf -- "$@"
    printf 'borrado: %s\n' "$what"
  fi
}

_gc_log() { # <log> <máx-KB> <rotaciones> <dry>
  local log=$1 max=$2 keep=$3 dry=$4 kb i
  [[ -f $log ]] || return 0
  kb=$(($(wc -c <"$log") / 1024))
  ((kb >= max)) || return 0
  if ((dry)); then
    printf 'se rotaría: relay.log (%s KB)\n' "$kb"
    return 0
  fi
  if ((keep < 1)); then
    : >"$log"
  else
    rm -f "$log.$keep"
    for ((i = keep - 1; i >= 1; i--)); do
      if [[ -f $log.$i ]]; then mv "$log.$i" "$log.$((i + 1))"; fi
    done
    mv "$log" "$log.1"
  fi
  printf 'rotado: relay.log (%s KB)\n' "$kb"
}

# Un review abierto (ni mergeado ni tomado a mano) todavía puede necesitar sus jobs.
_gc_review_open() {
  local s
  rstate_exists "$1" || return 1
  s=$(rstate_get "$1" .status)
  [[ $s != merged && $s != manual ]]
}

_gc_job_mtime() { # <dir del job> → epoch del último cambio
  local d=$1 f
  for f in "$d/result" "$d/log"; do
    if [[ -f $f ]]; then file_mtime "$f"; return 0; fi
  done
  file_mtime "$d"
}

# Jobs: se conserva siempre el último de cada ticket (resume y reply en frío lo usan), todos
# los de tickets con un job en curso o un review abierto, y los más nuevos que RETENTION_DAYS.
_gc_jobs() {
  local st=$1 cutoff=$2 dry=$3 f d id t
  local -A keep=() busy=() newest=() ticket_of=()
  for f in "$st"/queue/running/*.job "$st"/queue/pending/*.job; do
    { [[ -f $f ]] && job_read "$f"; } || continue
    keep[${JOB[JOB_ID]}]=1
    busy[${JOB[TICKET]:-?}]=1
  done
  for f in "$st"/queue/done/*.job; do
    { [[ -f $f ]] && job_read "$f"; } || continue
    id=${JOB[JOB_ID]} t=${JOB[TICKET]:-?}
    ticket_of[$id]=$t
    if [[ -z ${newest[$t]:-} || $id > ${newest[$t]} ]]; then newest[$t]=$id; fi
  done
  JOB=()
  for t in "${!newest[@]}"; do keep[${newest[$t]}]=1; done
  for d in "$st"/jobs/*/; do
    d=${d%/}
    id=${d##*/}
    [[ $id =~ $JOB_ID_RE && -z ${keep[$id]:-} ]] || continue
    t=${ticket_of[$id]:-}
    if [[ -n $t ]] && { [[ -n ${busy[$t]:-} ]] || _gc_review_open "$t"; }; then continue; fi
    (($(_gc_job_mtime "$d") < cutoff)) || continue
    _gc_rm "$dry" "job $id${t:+ ($t)}" "$d" "$st/queue/done/$id.job"
  done
  # .job terminados sin directorio (p. ej. cancelados antes de correr)
  for f in "$st"/queue/done/*.job; do
    [[ -f $f ]] || continue
    id=$(basename "$f" .job)
    [[ ! -d $st/jobs/$id && -z ${keep[$id]:-} ]] || continue
    (($(file_mtime "$f") < cutoff)) || continue
    _gc_rm "$dry" "job $id" "$f"
  done
}

# Reviews cerrados (mergeado o tomado a mano): estado, hallazgos de personas y lock.
_gc_reviews() {
  local st=$1 cutoff=$2 dry=$3 f t s
  for f in "$st"/reviews/*.json; do
    [[ -f $f ]] || continue
    t=$(basename "$f" .json)
    s=$(jq -r '.status // ""' "$f" 2>/dev/null || true)
    [[ $s == merged || $s == manual ]] || continue
    (($(file_mtime "$f") < cutoff)) || continue
    _gc_rm "$dry" "review $t ($s)" "$f" "$st/reviews/$t" "$st/locks/review-$t.lock"
  done
}

_gc_old_files() { # <dry> <cutoff> <qué> <archivos…>
  local dry=$1 cutoff=$2 what=$3 f
  shift 3
  for f in "$@"; do
    [[ -f $f ]] || continue
    (($(file_mtime "$f") < cutoff)) || continue
    _gc_rm "$dry" "$what $(basename "$f")" "$f"
  done
}
