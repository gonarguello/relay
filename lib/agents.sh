# shellcheck shell=bash
# Adaptadores de agente (docs/design.md §8.0). El core nunca compara nombres de agente:
# todo lo específico vive en agents/<nombre>.sh.

if [[ -n ${_RELAY_AGENTS_LOADED:-} ]]; then return 0; fi
_RELAY_AGENTS_LOADED=1

AGENT_REQUIRED_VARS=(AGENT_NAME AGENT_BIN AGENT_SESSION_MODE AGENT_QUESTION_MODE AGENT_SKILLS_DIR)
AGENT_REQUIRED_FUNCS=(agent_start_argv agent_resume_argv agent_startup_dialog agent_preflight)

agents_available() {
  local f
  for f in "$RELAY_HOME"/agents/*.sh; do
    [[ -f $f ]] || continue
    f=${f##*/}
    printf '%s\n' "${f%.sh}"
  done
}

agent_known() { [[ $1 =~ ^[a-z][a-z0-9_-]*$ && -f $RELAY_HOME/agents/$1.sh ]]; }

# agent_load <nombre> — carga el adaptador (reemplaza al anterior) y valida su contrato.
agent_load() {
  local name=$1 v f
  agent_known "$name" || die "agente desconocido '$name' (disponibles: $(agents_available | paste -sd' ' -))"
  unset AGENT_NAME AGENT_BIN AGENT_HC_APP AGENT_SESSION_MODE AGENT_QUESTION_MODE \
    AGENT_SKILLS_DIR AGENT_INSTRUCTIONS_ALIAS
  unset -f "${AGENT_REQUIRED_FUNCS[@]}" agent_discover_session agent_answer_native agent_session_exists \
    2>/dev/null || true
  # shellcheck source=/dev/null
  source "$RELAY_HOME/agents/$name.sh"
  for v in "${AGENT_REQUIRED_VARS[@]}"; do
    [[ -n ${!v:-} ]] || die "adaptador $name: falta $v"
  done
  for f in "${AGENT_REQUIRED_FUNCS[@]}"; do
    declare -F "$f" >/dev/null || die "adaptador $name: falta la función $f"
  done
  [[ $AGENT_NAME == "$name" ]] || die "adaptador $name: AGENT_NAME=$AGENT_NAME no coincide"
  case $AGENT_SESSION_MODE in
    preassign) ;;
    discover) declare -F agent_discover_session >/dev/null || die "adaptador $name: SESSION_MODE=discover requiere agent_discover_session" ;;
    *) die "adaptador $name: AGENT_SESSION_MODE inválido ($AGENT_SESSION_MODE)" ;;
  esac
  case $AGENT_QUESTION_MODE in
    native | relay-ask) ;;
    *) die "adaptador $name: AGENT_QUESTION_MODE inválido ($AGENT_QUESTION_MODE)" ;;
  esac
}

# agent_resolve <pedido> <clave-default> → nombre validado contra adaptadores y ALLOWED_AGENTS.
agent_resolve() {
  local want=${1:-} allowed
  [[ -n $want ]] || want=$(cfg "$2")
  [[ -n $want ]] || die "no hay agente: pasalo como argumento o configurá $2"
  agent_known "$want" || die "agente desconocido '$want' (disponibles: $(agents_available | paste -sd' ' -))"
  allowed=$(cfg ALLOWED_AGENTS)
  if [[ -n $allowed && " $allowed " != *" $want "* ]]; then
    die "el proyecto no admite el agente '$want' (ALLOWED_AGENTS: $allowed)"
  fi
  printf '%s' "$want"
}

# Argumentos extra por agente desde config (AGENT_EXTRA_ARGS_<nombre>), separados por espacios.
agent_extra_args() {
  local -n _out=$1
  read -ra _out <<<"$(cfg "AGENT_EXTRA_ARGS_$AGENT_NAME")"
}

# agent_argv <start|resume> <session> <prompt> <array-destino>
agent_argv() {
  local mode=$1 sid=$2 prompt=$3
  local -n _argv=$4
  _argv=()
  if [[ $mode == start ]]; then
    mapfile -d '' _argv < <(agent_start_argv "$sid" "$prompt")
  else
    mapfile -d '' _argv < <(agent_resume_argv "$sid" "$prompt")
  fi
  ((${#_argv[@]})) || die "adaptador $AGENT_NAME: argv vacío"
}

new_session_id() {
  if has_cmd uuidgen; then
    uuidgen | tr '[:upper:]' '[:lower:]'
  else
    cat /proc/sys/kernel/random/uuid
  fi
}

# Herramientas de preflight compartidas por los adaptadores ----------------------------

# Copia de seguridad única por archivo y por corrida de install.
backup_once() {
  local f=$1 stamp
  [[ -f $f ]] || return 0
  stamp=${RELAY_BACKUP_STAMP:-$(date +%Y%m%d-%H%M%S)}
  [[ -f $f.relay-bak.$stamp ]] || cp -p "$f" "$f.relay-bak.$stamp"
}

# Registra lo que relay agregó, para poder revertirlo con install.sh --uninstall.
manifest_add() {
  local f
  f="$(relay_state_dir)/install-manifest"
  mkdir -p "$(dirname "$f")"
  grep -qxF "$*" "$f" 2>/dev/null || printf '%s\n' "$*" >>"$f"
}

# json_set_file <archivo> <filtro-jq> [args jq…] — edita un JSON en sitio de forma atómica.
json_set_file() {
  local f=$1 filter=$2 tmp
  shift 2
  tmp=$(mktemp "$f.relay-tmp.XXXXXX")
  if [[ -f $f ]]; then
    jq "$@" "$filter" "$f" >"$tmp" || { rm -f "$tmp"; return 1; }
  else
    jq -n "$@" "$filter" >"$tmp" || { rm -f "$tmp"; return 1; }
  fi
  if [[ -f $f ]]; then chmod "$(file_mode "$f")" "$tmp"; fi
  mv "$tmp" "$f"
}

# Enlaza las skills de relay en el directorio de skills del agente cargado.
agent_link_skills() {
  local dir src dst
  dir=$(expand_tilde "$AGENT_SKILLS_DIR")
  mkdir -p "$dir"
  for src in "$RELAY_HOME"/skills/*/; do
    src=${src%/}
    [[ -f $src/SKILL.md ]] || continue
    dst="$dir/$(basename "$src")"
    if [[ -e $dst && ! -L $dst ]]; then
      log_warn "$AGENT_NAME: $dst existe y no es un symlink; no lo piso"
      continue
    fi
    ln -sfn "$src" "$dst"
    manifest_add "symlink $dst"
  done
  log_ok "$AGENT_NAME: skills enlazadas en $dir"
}
