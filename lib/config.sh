# shellcheck shell=bash
# Configuración de relay: machine.conf (por máquina), project.conf y team.conf (por proyecto).
#
# Formato KEY=VALUE. Los archivos se PARSEAN, nunca se ejecutan (no `source`):
#   - clave: ^[A-Z][A-Za-z0-9_]*  (sufijos en minúscula permitidos: AGENT_EXTRA_ARGS_claude)
#   - valor: "entre comillas dobles", 'simples' o sin comillas; ` #comentario` al final se ignora
#   - nada se evalúa: $(…), `…` y $VAR quedan literales
# Precedencia: flag CLI > env RELAY_<CLAVE> > project.conf > machine.conf > default.

if [[ -n ${_RELAY_CONFIG_LOADED:-} ]]; then return 0; fi
_RELAY_CONFIG_LOADED=1

declare -gA RELAY_CFG=()
declare -gA RELAY_CFG_SRC=()
declare -gA RELAY_TEAM=()

config_defaults() {
  # shellcheck disable=SC2088 # el '~' se expande recién en cfg_path
  local -A d=(
    # máquina
    [NODE]=local
    [WORKSPACES_ROOT]='~/Documents/Workspace'
    [REMOTE_MACHINE]=''
    [MAX_WORKERS]=2
    [VALIDATION_LEVEL]=standard
    [ASK_TIMEOUT]=900
    [AGENT_IDLE_TIMEOUT]=1800
    [KEEP_TERMINAL_ON]=failed
    [SWITCH_HANDOVER_TIMEOUT]=600
    [SWITCH_TIMEOUT]=900
    [DEFAULT_AGENT]=claude
    [DEFAULT_REVIEWER_AGENT]=codex
    [DEFAULT_FIXER_AGENT]=claude
    [DEFAULT_TRACKER_AGENT]=claude
    [TELEGRAM_BOT_TOKEN]=''
    [TELEGRAM_CHAT_ID]=''
    [POLL_INTERVAL]=300
    [RETENTION_DAYS]=30
    [LOG_MAX_KB]=1024
    [LOG_KEEP]=3
    # proyecto
    [PROJECT]=''
    [REPOS]=''
    [BASE_BRANCH]=main
    [BRANCH_TYPES]='feat fix'
    [START_CMD]=''
    [START_MODE]=foreground
    [STOP_CMD]=''
    [TRACKER]=none
    [TRACKER_PROJECT]=''
    [TRACKER_URL_TEMPLATE]=''
    [TRACKER_DONE_STATUS]=''
    [ALLOWED_AGENTS]=''
    [REVIEW_MODE]=self
    [MAX_REVIEW_ROUNDS]=2
    [MERGE_METHOD]=squash
    [VALIDATE_MINIMAL]=''
    [VALIDATE_STANDARD]=''
    [VALIDATE_FULL]=''
  )
  local k
  for k in "${!d[@]}"; do
    RELAY_CFG[$k]=${d[$k]}
    RELAY_CFG_SRC[$k]=default
  done
}

# _config_parse_value <crudo> → deja el valor en REPLY; falla si está mal formado.
_config_parse_value() {
  local raw=$1 q rest
  raw=${raw##+([[:space:]])}
  if [[ $raw == \"* || $raw == \'* ]]; then
    q=${raw:0:1}
    rest=${raw:1}
    [[ $rest == *"$q"* ]] || return 1
    REPLY=${rest%%"$q"*}
    rest=${rest#*"$q"}
    rest=${rest##+([[:space:]])}
    [[ -z $rest || $rest == \#* ]] || return 1
  else
    REPLY=${raw%%+([[:space:]])\#*}
    REPLY=${REPLY%%+([[:space:]])}
  fi
  return 0
}

# config_parse_file <archivo> [etiqueta] — carga claves en RELAY_CFG.
config_parse_file() {
  local file=$1 src=${2:-$1} line n=0 key
  [[ -r $file ]] || return 1
  while IFS= read -r line || [[ -n $line ]]; do
    n=$((n + 1))
    line=${line%$'\r'}
    line=${line##+([[:space:]])}
    [[ -z $line || $line == \#* ]] && continue
    if [[ $line =~ ^([A-Z][A-Za-z0-9_]*)=(.*)$ ]]; then
      key=${BASH_REMATCH[1]}
      if _config_parse_value "${BASH_REMATCH[2]}"; then
        RELAY_CFG[$key]=$REPLY
        RELAY_CFG_SRC[$key]=$src
      else
        log_warn "$src:$n: valor mal formado para $key (línea ignorada)"
      fi
    else
      log_warn "$src:$n: línea ignorada (se espera CLAVE=valor)"
    fi
  done <"$file"
  return 0
}

# Variables RELAY_<CLAVE> del entorno pisan cualquier archivo (solo claves conocidas).
config_apply_env() {
  local k v
  for k in "${!RELAY_CFG[@]}"; do
    v="RELAY_$k"
    if [[ -n ${!v+x} ]]; then
      RELAY_CFG[$k]=${!v}
      RELAY_CFG_SRC[$k]='env'
    fi
  done
}

machine_conf_path() { printf '%s' "${RELAY_MACHINE_CONF:-$(relay_config_dir)/machine.conf}"; }

config_load_machine() {
  if [[ -n ${_RELAY_MACHINE_LOADED:-} ]]; then return 0; fi
  _RELAY_MACHINE_LOADED=1
  config_defaults
  local f
  f=$(machine_conf_path)
  if [[ -f $f ]]; then
    config_parse_file "$f" machine.conf
    config_check_secret_perms "$f"
  fi
  config_apply_env
}

config_load_project() {
  config_parse_file "$1" project.conf || die "no se puede leer $1"
  config_apply_env
}

# Un archivo con secretos debe ser 600.
config_check_secret_perms() {
  local f=$1 mode
  if grep -Eq '^(TELEGRAM_BOT_TOKEN)=[^[:space:]]' "$f" 2>/dev/null; then
    mode=$(file_mode "$f") || return 0
    if [[ $mode != 600 && $mode != 400 ]]; then
      log_warn "$f contiene secretos y tiene permisos $mode; corré: chmod 600 $f"
    fi
  fi
}

cfg() {
  local k=$1
  if [[ -n ${RELAY_CFG[$k]+x} ]]; then
    printf '%s' "${RELAY_CFG[$k]}"
  else
    printf '%s' "${2:-}"
  fi
}

cfg_set() {
  RELAY_CFG[$1]=$2
  RELAY_CFG_SRC[$1]=${3:-flag}
}

cfg_path() { expand_tilde "$(cfg "$1")"; }

cfg_int() {
  local v
  v=$(cfg "$1")
  [[ $v =~ ^[0-9]+$ ]] || die "config $1 debe ser un entero (valor: '$v', origen: ${RELAY_CFG_SRC[$1]:-?})"
  printf '%s' "$v"
}

# --- team.conf: alias=github_handle -----------------------------------------

team_load() {
  local file=$1 line n=0
  RELAY_TEAM=()
  [[ -r $file ]] || return 0
  while IFS= read -r line || [[ -n $line ]]; do
    n=$((n + 1))
    line=${line%$'\r'}
    line=${line##+([[:space:]])}
    [[ -z $line || $line == \#* ]] && continue
    if [[ $line =~ ^([a-z0-9][a-z0-9_.-]*)=([A-Za-z0-9](-?[A-Za-z0-9])*)[[:space:]]*(#.*)?$ ]]; then
      RELAY_TEAM[${BASH_REMATCH[1]}]=${BASH_REMATCH[2]}
    else
      log_warn "team.conf:$n: línea ignorada (se espera alias=github_handle)"
    fi
  done <"$file"
  return 0
}

# team_handle <alias> → handle de GitHub; falla si el alias no está en team.conf.
team_handle() {
  local alias=$1
  if [[ -n ${RELAY_TEAM[$alias]+x} ]]; then
    printf '%s' "${RELAY_TEAM[$alias]}"
    return 0
  fi
  local known
  known=$(join_by ', ' "${!RELAY_TEAM[@]}")
  die "reviewer '$alias' no está en team.conf (conocidos: ${known:-ninguno})"
}

# config_file_set <archivo> <CLAVE> <valor> — reemplaza CLAVE=… (o la agrega al final) sin
# tocar el resto del archivo, su comentario al final de línea ni sus permisos. El valor no
# puede tener comillas dobles ni saltos de línea.
config_file_set() {
  local f=$1 k=$2 v=$3 tmp
  [[ $k =~ ^[A-Z][A-Za-z0-9_]*$ ]] || die "clave de config inválida: $k"
  [[ $v != *'"'* && $v != *$'\n'* ]] || die "valor inválido para $k (sin comillas dobles ni saltos de línea)"
  [[ -f $f ]] || { (umask 077 && : >"$f"); }
  tmp=$(mktemp "$f.tmp.XXXXXX")
  K=$k V=$v awk '
    BEGIN { k = ENVIRON["K"]; v = ENVIRON["V"]; done = 0 }
    !done && index($0, k "=") == 1 {
      c = ""
      if (match($0, /[ \t]+#[^"]*$/)) c = substr($0, RSTART)
      print k "=\"" v "\"" c; done = 1; next
    }
    { print }
    END { if (!done) print k "=\"" v "\"" }' "$f" >"$tmp"
  chmod "$(file_mode "$f")" "$tmp"
  mv "$tmp" "$f"
}
