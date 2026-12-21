# shellcheck shell=bash
# relay doctor — diagnóstico de la instalación y del estado de esta máquina (y del nodo remoto).

cmd_doctor_usage() {
  cat <<'EOF'
Uso: relay doctor [--remote]

Revisa esta máquina: dependencias, instalación y configuración, agentes, el nodo remoto
(desde la máquina local), servicios systemd y Telegram (en el nodo remoto), la cola de jobs
y el mantenimiento (log, estado, worktrees viejos). Si estás dentro de un workspace, también
su configuración y el acceso a los repos.

  --remote   además corre relay doctor en el nodo remoto (REMOTE_MACHINE)

Sale con 1 si encuentra algún problema (✖). Los avisos (⚠) no cambian el código de salida.
EOF
}

DOC_ERR=0 DOC_WARN=0
SYSTEMCTL_BIN=${RELAY_SYSTEMCTL_BIN:-systemctl}
if [[ -t 1 && -z ${NO_COLOR:-} ]]; then
  _D_R=$'\e[31m' _D_G=$'\e[32m' _D_Y=$'\e[33m' _D_B=$'\e[1m' _D_0=$'\e[0m'
else
  _D_R='' _D_G='' _D_Y='' _D_B='' _D_0=''
fi
_d_head() { printf '\n%s%s%s\n' "$_D_B" "$1" "$_D_0"; }
_d_ok() { printf '  %s✔%s %s\n' "$_D_G" "$_D_0" "$1"; }
_d_info() { printf '  · %s\n' "$1"; }
_d_warn() { DOC_WARN=$((DOC_WARN + 1)); printf '  %s⚠%s %s\n' "$_D_Y" "$_D_0" "$1"; }
_d_err() { DOC_ERR=$((DOC_ERR + 1)); printf '  %s✖%s %s\n' "$_D_R" "$_D_0" "$1"; }
# _d_need <requerido:0|1> <mensaje> — error si es requerido, aviso si no.
_d_need() { if (($1)); then _d_err "$2"; else _d_warn "$2"; fi; }

cmd_doctor() {
  local remote=0
  while (($#)); do
    case $1 in
      -h | --help) cmd_doctor_usage; return 0 ;;
      --remote) remote=1; shift ;;
      *) die "argumento inesperado: $1" ;;
    esac
  done
  config_load_machine 2>/dev/null
  local node
  node=$(cfg NODE)
  printf '%srelay %s%s (%s) · %s · NODE=%s\n' "$_D_B" "$RELAY_VERSION" "$_D_0" "$(_doc_commit)" "$(hostname -s 2>/dev/null || hostname)" "$node"

  _doc_deps "$node"
  _doc_install "$node"
  _doc_agents "$node"
  if [[ $node == local ]]; then _doc_remote; else _doc_services; fi
  _doc_queue "$node"
  _doc_maintenance
  if (ws_find_root "$PWD") >/dev/null 2>&1; then _doc_workspace "$node"; fi

  local rc=0
  printf '\n'
  if ((DOC_ERR)); then
    printf '%s%s problema(s)%s, %s aviso(s)\n' "$_D_R" "$DOC_ERR" "$_D_0" "$DOC_WARN"
    rc=1
  elif ((DOC_WARN)); then
    printf 'Sin problemas; %s aviso(s)\n' "$DOC_WARN"
  else
    printf '%sTodo en orden%s\n' "$_D_G" "$_D_0"
  fi
  if ((remote)) && [[ $node == local ]]; then
    local m
    m=$(cfg REMOTE_MACHINE)
    if [[ -z $m ]]; then
      log_warn "no hay REMOTE_MACHINE configurada"
    else
      printf '\n%s══ %s ══%s\n' "$_D_B" "$m" "$_D_0"
      hc_remote_exec "$m" 120 relay doctor || rc=1
    fi
  fi
  return "$rc"
}

_doc_commit() { git -C "$RELAY_HOME" rev-parse --short HEAD 2>/dev/null || echo "sin git"; }

# --- dependencias ----------------------------------------------------------------------

_doc_deps() {
  local node=$1 remote=0 v maj min
  [[ $node == remote ]] && remote=1
  _d_head "Dependencias"
  _d_ok "bash $BASH_VERSION"
  if has_cmd git; then
    v=$(git --version | awk '{print $3}')
    IFS=. read -r maj min _ <<<"$v"
    if ((maj > 2 || (maj == 2 && min >= 38))); then _d_ok "git $v"; else _d_err "git $v: se requiere >= 2.38"; fi
  else
    _d_err "git no está instalado"
  fi
  if has_cmd jq; then _d_ok "jq"; else _d_err "jq no está instalado"; fi
  if [[ -n ${RELAY_NO_GH:-} ]]; then
    _d_info "gh desactivado (RELAY_NO_GH)"
  elif ! has_cmd gh; then
    _d_need "$remote" "gh no está instalado (PRs y review loop)"
  elif gh auth status >/dev/null 2>&1; then
    _d_ok "gh autenticado"
  else
    _d_need "$remote" "gh no está autenticado: gh auth login"
  fi
  if ! has_cmd "$HC_BIN"; then
    _d_need "$remote" "hc no está instalado (terminales y agentes)"
  elif _hc ls >/dev/null 2>&1; then
    _d_ok "hc responde"
  else
    _d_err "hc no responde (¿está corriendo herdr-core?)"
  fi
  if ((remote)); then
    if has_cmd "${RELAY_FLOCK_BIN:-flock}"; then _d_ok "flock"; else _d_err "flock no está instalado (slots de la cola)"; fi
    if [[ -n $(cfg TELEGRAM_BOT_TOKEN) ]] && ! has_cmd "${RELAY_CURL_BIN:-curl}"; then _d_err "curl no está instalado (bot de Telegram)"; fi
  else
    if app_available; then _d_ok "herdr-app abierto"; else _d_warn "herdr-app no está abierto: los jobs corren igual, pero no los ves"; fi
  fi
}

# --- instalación y configuración --------------------------------------------------------

_doc_resolve() { # <ruta> → destino final de una cadena de symlinks
  local p=$1 d
  while [[ -L $p ]]; do
    d=$(cd -P "$(dirname "$p")" && pwd)
    p=$(readlink "$p")
    [[ $p == /* ]] || p=$d/$p
  done
  printf '%s' "$(cd -P "$(dirname "$p")" 2>/dev/null && pwd)/$(basename "$p")"
}

_doc_install() {
  local node=$1 f p k mode
  _d_head "Instalación"
  p=$(command -v relay 2>/dev/null || true)
  if [[ -z $p ]]; then
    _d_warn "relay no está en el PATH (./install.sh lo enlaza en ~/.local/bin)"
  elif [[ $(_doc_resolve "$p") != "$RELAY_HOME/bin/relay" ]]; then
    _d_warn "relay del PATH ($p) no es este ($RELAY_HOME)"
  else
    _d_ok "relay en el PATH → $RELAY_HOME"
  fi
  f=$(machine_conf_path)
  if [[ ! -f $f ]]; then
    _d_err "falta $f: corré ./install.sh"
  else
    mode=$(file_mode "$f")
    if [[ $mode == 600 || $mode == 400 ]]; then
      _d_ok "machine.conf ($mode)"
    elif [[ -n $(cfg TELEGRAM_BOT_TOKEN) ]]; then
      _d_err "machine.conf tiene el token de Telegram y permisos $mode: chmod 600 $f"
    else
      _d_warn "machine.conf con permisos $mode: chmod 600 $f"
    fi
  fi
  [[ $node == local || $node == remote ]] || _d_err "NODE='$node' (tiene que ser local o remote)"
  for k in MAX_WORKERS ASK_TIMEOUT AGENT_IDLE_TIMEOUT POLL_INTERVAL RETENTION_DAYS LOG_MAX_KB LOG_KEEP; do
    [[ $(cfg "$k") =~ ^[0-9]+$ ]] || _d_err "$k='$(cfg "$k")' no es un entero (${RELAY_CFG_SRC[$k]:-?})"
  done
  p=$(cfg_path WORKSPACES_ROOT)
  if [[ -d $p ]]; then _d_ok "WORKSPACES_ROOT $p"; else _d_err "WORKSPACES_ROOT $p no existe"; fi
  p=$(relay_state_dir)
  if mkdir -p "$p" 2>/dev/null && [[ -w $p ]]; then _d_ok "estado en $p"; else _d_err "no puedo escribir en $p"; fi
}

# --- agentes ----------------------------------------------------------------------------

_doc_agents() {
  local node=$1 name dir src missing k a
  local -A installed=()
  _d_head "Agentes"
  for name in $(agents_available); do
    agent_load "$name"
    if ! has_cmd "$AGENT_BIN"; then
      _d_info "$name: no instalado"
      continue
    fi
    installed[$name]=1
    dir=$(expand_tilde "$AGENT_SKILLS_DIR")
    missing=()
    for src in "$RELAY_HOME"/skills/*/; do
      src=${src%/}
      [[ -f $src/SKILL.md ]] || continue
      [[ -L $dir/${src##*/} && $(readlink "$dir/${src##*/}") == "$src" ]] || missing+=("${src##*/}")
    done
    if ((${#missing[@]})); then
      _d_warn "$name: faltan skills de relay (${missing[*]}): ./install.sh --agents"
    else
      _d_ok "$name: skills de relay enlazadas"
    fi
  done
  # los agentes por rol tienen que estar instalados donde corren: en el nodo remoto, todos
  if [[ $node == remote ]]; then
    for k in DEFAULT_AGENT DEFAULT_REVIEWER_AGENT DEFAULT_FIXER_AGENT DEFAULT_TRACKER_AGENT; do
      a=$(cfg "$k")
      [[ -n ${installed[$a]:-} ]] || _d_err "$k=$a no está instalado en este nodo"
    done
  else
    a=$(cfg DEFAULT_AGENT)
    [[ -n ${installed[$a]:-} ]] || _d_warn "DEFAULT_AGENT=$a no está instalado acá (relay resume lo usa)"
  fi
}

# --- nodo remoto (desde la máquina local) -------------------------------------------------

_doc_remote() {
  local m info rnode rcommit
  _d_head "Nodo remoto"
  m=$(cfg REMOTE_MACHINE)
  if [[ -z $m ]]; then
    _d_warn "sin REMOTE_MACHINE: dispatch, switch y review loop no están disponibles"
    return 0
  fi
  if ! info=$(RELAY_REMOTE_TIMEOUT=20 remote_worker info 2>/dev/null); then
    _d_err "$m no responde a relay-worker (hc machine ls: ¿conectada? ¿relay instalado allá?)"
    return 0
  fi
  rnode=$(jq -r '.node // ""' <<<"$info")
  rcommit=$(jq -r '.commit // ""' <<<"$info")
  if [[ $rnode != remote ]]; then
    _d_err "$m tiene NODE=$rnode (tiene que ser remote)"
  else
    _d_ok "$m responde (relay ${rcommit:-?})"
  fi
  if [[ -n $rcommit && $rcommit != "$(_doc_commit)" ]]; then
    _d_warn "$m tiene relay en ${rcommit}, acá en $(_doc_commit): git pull allá y systemctl --user restart relay-bot"
  fi
}

# --- servicios (nodo remoto) ----------------------------------------------------------------

_doc_services() {
  local tg=0 out
  _d_head "Servicios"
  [[ -n $(cfg TELEGRAM_BOT_TOKEN) && -n $(cfg TELEGRAM_CHAT_ID) ]] && tg=1
  if ! has_cmd "$SYSTEMCTL_BIN"; then
    _d_warn "sin systemd: ni relay-bot ni relay-poll.timer pueden correr solos"
  else
    if "$SYSTEMCTL_BIN" --user is-active --quiet relay-poll.timer 2>/dev/null; then
      _d_ok "relay-poll.timer activo (cada $(cfg POLL_INTERVAL)s)"
    else
      _d_warn "relay-poll.timer no está activo: modo other, auto-merge, recover y gc no corren solos (./install.sh --node remote --poll)"
    fi
    if ((tg)); then
      if "$SYSTEMCTL_BIN" --user is-active --quiet relay-bot 2>/dev/null; then
        _d_ok "relay-bot activo"
      else
        _d_err "relay-bot no está activo: systemctl --user status relay-bot (o ./install.sh --node remote --bot)"
      fi
    fi
    if has_cmd loginctl && [[ $(loginctl show-user "$USER" -p Linger --value 2>/dev/null) != yes ]]; then
      _d_warn "sin linger: los servicios se detienen al cerrar sesión (sudo loginctl enable-linger $USER)"
    fi
  fi
  if ((!tg)); then
    _d_info "Telegram sin configurar: los avisos quedan solo en la ventana y en el log"
    return 0
  fi
  if [[ ! $(cfg TELEGRAM_BOT_TOKEN) =~ ^[0-9]+:[A-Za-z0-9_-]+$ ]]; then
    _d_err "TELEGRAM_BOT_TOKEN con formato inválido"
    return 0
  fi
  # el token va en un archivo de config de curl, nunca en argv ni en la salida
  if out=$("${RELAY_CURL_BIN:-curl}" -sS --max-time 10 \
    -K <(printf 'url = "%s/bot%s/getMe"\n' "${RELAY_TELEGRAM_API:-https://api.telegram.org}" "$(cfg TELEGRAM_BOT_TOKEN)") 2>/dev/null) &&
    [[ $(jq -r '.ok // false' <<<"$out" 2>/dev/null) == true ]]; then
    _d_ok "Telegram: bot @$(jq -r '.result.username // "?"' <<<"$out")"
  else
    _d_err "Telegram rechazó el token o no hay conexión (relay-bot test)"
  fi
}

# --- cola ----------------------------------------------------------------------------------

_doc_queue() {
  local node=$1 q f id n_run=0 n_pend=0 old=0 slots=0 i t s
  q=$(queue_dir)
  for f in "$q"/running/*.job; do [[ -f $f ]] && n_run=$((n_run + 1)); done
  for f in "$q"/pending/*.job; do
    [[ -f $f ]] || continue
    n_pend=$((n_pend + 1))
    if (($(date +%s) - $(file_mtime "$f") > 600)); then old=$((old + 1)); fi
  done
  [[ $node == remote ]] || ((n_run + n_pend)) || return 0
  _d_head "Cola"
  _d_info "$n_run job(s) en curso, $n_pend pendiente(s)"
  while IFS= read -r id; do
    [[ -n $id ]] || continue
    job_read "$q/running/$id.job" || continue
    _d_err "$id (${JOB[TICKET]}) quedó colgado: su worker ya no existe (relay-worker recover; el poll lo hace solo)"
  done < <(queue_stale_running)
  JOB=()
  if ((old)); then
    for ((i = 1; i <= $(cfg MAX_WORKERS); i++)); do
      if hc_exists "relay-slot-$i"; then slots=$((slots + 1)); fi
    done
    ((slots)) || _d_warn "$old job(s) pendiente(s) hace más de 10 min sin slots activos: relay-worker drain"
  fi
  n_run=0
  for f in "$(relay_state_dir)"/jobs/*/ask.json; do [[ -f $f ]] && n_run=$((n_run + 1)); done
  ((n_run == 0)) || _d_info "$n_run pregunta(s) esperando respuesta (relay status --remote)"
  for f in "$(relay_state_dir)"/reviews/*.json; do
    [[ -f $f ]] || continue
    t=$(basename "$f" .json)
    s=$(jq -r '.status // ""' "$f" 2>/dev/null)
    case $s in
      need-input) _d_warn "$t necesita una decisión: relay review $t continue|merge|takeover" ;;
      waiting-review) _d_info "$t espera el review de @$(jq -r '.reviewer // "?"' "$f")" ;;
      merging) _d_info "$t espera los checks para el auto-merge" ;;
    esac
  done
}

# --- mantenimiento ---------------------------------------------------------------------------

_doc_maintenance() {
  local st log kb max stamp n root d wt ts last now name size total=0
  local -a stale=()
  st=$(relay_state_dir)
  log=$st/logs/relay.log
  now=$(date +%s)
  _d_head "Mantenimiento"
  max=$(cfg LOG_MAX_KB)
  if [[ -f $log ]]; then
    kb=$(($(wc -c <"$log") / 1024))
    if [[ $max =~ ^[0-9]+$ ]] && ((kb > 2 * max)); then
      _d_warn "relay.log pesa $kb KB (rota a $max KB): relay gc"
    else
      _d_ok "relay.log $kb KB (rota a $max KB)"
    fi
  fi
  _d_info "estado: $(du_kb "$st") KB en $st"
  stamp=$(cat "$st/gc.stamp" 2>/dev/null || true)
  if [[ $stamp =~ ^[0-9]+$ ]]; then
    _d_info "última limpieza hace $(((now - stamp) / 3600)) h"
  else
    _d_info "nunca se corrió relay gc"
  fi
  if [[ $(cfg RETENTION_DAYS) =~ ^[0-9]+$ ]]; then
    n=$(gc_run --dry-run 2>/dev/null | grep -c . || true)
    ((n == 0)) || _d_info "relay gc borraría $n cosa(s) (relay gc --dry-run)"
  fi
  # worktrees de tickets sin actividad hace más de 7 días y sin job ni review abierto
  root=$(cfg_path WORKSPACES_ROOT)
  for d in "$root"/*/.worktrees/*/; do
    d=${d%/}
    [[ -d $d ]] || continue
    name=${d##*/}
    if ticket_valid "$name"; then
      if [[ -n $(_doc_active "$name") ]]; then continue; fi
      if rstate_exists "$name" && [[ ! $(rstate_get "$name" .status) =~ ^(merged|manual)$ ]]; then continue; fi
    fi
    last=$(file_mtime "$d")
    for wt in "$d"/*/; do
      ts=$(git -C "$wt" log -1 --format=%ct 2>/dev/null || true)
      [[ $ts =~ ^[0-9]+$ ]] && ((ts > last)) && last=$ts
    done
    (((now - last) / 86400 >= 7)) || continue
    size=$(du_kb "$d")
    total=$((total + size))
    stale+=("$(basename "$(dirname "$(dirname "$d")")")/$name ($(((now - last) / 86400)) d, $((size / 1024)) MB)")
  done
  if ((${#stale[@]})); then
    _d_warn "${#stale[@]} directorio(s) de ticket sin actividad hace 7+ días ($((total / 1024)) MB): $(join_by ', ' "${stale[@]:0:6}")$( ((${#stale[@]} > 6)) && printf ' …')"
    _d_info "relay sync borra los ya mergeados; los demás, a mano (git worktree remove) si ya no sirven"
  fi
}

_doc_active() { # <T> → id del job en curso o pendiente del ticket en este nodo, o nada
  local f
  for f in "$(queue_dir)"/running/*.job "$(queue_dir)"/pending/*.job; do
    { [[ -f $f ]] && job_read "$f"; } || continue
    if [[ ${JOB[TICKET]} == "$1" ]]; then printf '%s' "${JOB[JOB_ID]}"; JOB=(); return 0; fi
  done
  JOB=()
}

# --- workspace -------------------------------------------------------------------------------

_doc_workspace() {
  local node=$1 repo dir base url slug perm a
  ws_load 2>/dev/null
  _d_head "Workspace $WS_NAME ($WS_CONF_SOURCE)"
  base=$(cfg BASE_BRANCH)
  while IFS= read -r repo; do
    dir=$WS_ROOT/$repo
    if ! git_is_repo "$dir"; then
      if [[ $node == remote ]]; then _d_info "$repo: no clonado (el primer job lo clona)"; else _d_warn "$repo: no está clonado en $dir"; fi
      continue
    fi
    if ! git_has_origin "$dir"; then _d_err "$repo: no tiene remote origin"; continue; fi
    if ! git_remote_branch_exists "$dir" "$base"; then _d_err "$repo: no existe origin/$base (BASE_BRANCH)"; continue; fi
    url=$(g "$dir" remote get-url origin)
    slug=''
    if [[ $url =~ github\.com[:/]([A-Za-z0-9._-]+/[A-Za-z0-9._-]+)$ ]]; then slug=${BASH_REMATCH[1]%.git}; fi
    if [[ -n $slug && -z ${RELAY_NO_GH:-} ]] && has_cmd gh; then
      perm=$(gh repo view "$slug" --json viewerPermission -q .viewerPermission 2>/dev/null || true)
      case $perm in
        ADMIN | MAINTAIN | WRITE) _d_ok "$repo ($slug, $perm)" ;;
        '') _d_err "$repo: gh no puede ver $slug" ;;
        *) _d_err "$repo: permiso $perm en $slug (relay necesita WRITE para PRs y merge)" ;;
      esac
    else
      _d_ok "$repo"
    fi
  done < <(ws_all_repos)
  local k v=''
  for k in "${!RELAY_CFG[@]}"; do
    if [[ $k == VALIDATE_* ]]; then v+=${RELAY_CFG[$k]}; fi
  done
  [[ -n $v ]] || _d_warn "sin VALIDATE_*: relay finish no valida nada antes de pushear"
  if [[ $(cfg REVIEW_MODE) == other ]] && ((${#RELAY_TEAM[@]} == 0)); then
    _d_err "REVIEW_MODE=other y team.conf no tiene revisores"
  fi
  for a in $(cfg ALLOWED_AGENTS); do
    agent_known "$a" || _d_warn "ALLOWED_AGENTS: '$a' no es un adaptador de relay"
  done
  if [[ $(cfg TRACKER) =~ ^(jira|linear)$ && -z $(cfg TRACKER_PROJECT) ]]; then
    _d_warn "TRACKER=$(cfg TRACKER) sin TRACKER_PROJECT"
  fi
}
