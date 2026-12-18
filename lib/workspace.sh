# shellcheck shell=bash
# Descubrimiento del workspace: carpeta que contiene <x>-docs/.relay/project.conf
# y los repos de código declarados en REPOS ("repo:alias ...").

if [[ -n ${_RELAY_WORKSPACE_LOADED:-} ]]; then return 0; fi
_RELAY_WORKSPACE_LOADED=1

# shellcheck disable=SC2034 # globales del workspace, usados por los comandos
WS_ROOT='' WS_NAME='' WS_DOCS='' WS_DOCS_NAME='' WS_CONF_SOURCE=''
declare -ga WS_REPOS=()          # repos de código, en orden de REPOS
declare -gA WS_ALIAS=()          # alias → repo
declare -gA WS_REPO_ALIAS=()     # repo → alias

# _docs_conf_ref <docs-dir> → ref de origin (HEAD, main o master) que contiene
# .relay/project.conf. Permite usar un clone cuyo checkout está en otra rama
# (p. ej. compartido con otro agente) sin tocarlo.
_docs_conf_ref() {
  local dir=$1 ref
  git -C "$dir" rev-parse --git-dir >/dev/null 2>&1 || return 1
  for ref in origin/HEAD origin/main origin/master; do
    if git -C "$dir" cat-file -e "$ref:.relay/project.conf" 2>/dev/null; then
      printf '%s' "$ref"
      return 0
    fi
  done
  return 1
}

_is_relay_docs() { [[ -f $1/.relay/project.conf ]] || _docs_conf_ref "$1" >/dev/null; }

# ws_find_root [dir] — sube desde dir buscando un *-docs con .relay/project.conf
# (en el árbol de trabajo o, si no, en origin). Setea WS_ROOT y WS_DOCS.
# RELAY_WORKSPACE_ROOT fuerza la raíz.
ws_find_root() {
  local d c found
  if [[ -n ${RELAY_WORKSPACE_ROOT:-} ]]; then
    d=$(cd "$RELAY_WORKSPACE_ROOT" 2>/dev/null && pwd -P) || return 1
  else
    d=$(cd "${1:-$PWD}" 2>/dev/null && pwd -P) || return 1
  fi
  while :; do
    found=()
    for c in "$d"/*-docs; do
      if _is_relay_docs "$c"; then found+=("$c"); fi
    done
    if ((${#found[@]} == 1)); then
      WS_ROOT=$d
      WS_DOCS=${found[0]}
      return 0
    fi
    if ((${#found[@]} > 1)); then
      die "workspace ambiguo en $d: hay más de un *-docs con .relay/project.conf"
    fi
    if [[ -n ${RELAY_WORKSPACE_ROOT:-} || $d == / ]]; then return 1; fi
    d=$(dirname "$d")
  done
}

# ws_load [dir] — carga config de máquina + proyecto + equipo y la lista de repos.
# shellcheck disable=SC2034 # WS_CONF_SOURCE lo leen worker y comandos
ws_load() {
  if [[ -n ${_WS_READY:-} ]]; then return 0; fi
  config_load_machine
  ws_find_root "${1:-$PWD}" ||
    die "no estás dentro de un workspace de relay (no hay <proyecto>-docs/.relay/project.conf en ${1:-$PWD} ni en sus carpetas padre). Para configurarlo: relay setup"
  # shellcheck disable=SC2034
  WS_NAME=$(basename "$WS_ROOT")
  WS_DOCS_NAME=$(basename "$WS_DOCS")
  # En el nodo remoto los clones son compartidos y nadie edita la config ahí: se lee
  # siempre de origin. En local manda el árbol de trabajo (puede estar editándose),
  # salvo que el checkout esté en una rama sin config.
  local conf_dir="$WS_DOCS/.relay" ref=''
  if [[ $(cfg NODE) == remote || ! -f $conf_dir/project.conf ]]; then
    ref=$(_docs_conf_ref "$WS_DOCS") || true
  fi
  if [[ -n $ref ]]; then
    conf_dir=$(mktemp -d "${TMPDIR:-/tmp}/relay-conf.XXXXXX")
    _WS_TMP=$conf_dir
    trap 'rm -rf "${_WS_TMP:-}"' EXIT
    git -C "$WS_DOCS" show "$ref:.relay/project.conf" >"$conf_dir/project.conf"
    git -C "$WS_DOCS" show "$ref:.relay/team.conf" >"$conf_dir/team.conf" 2>/dev/null || true
    WS_CONF_SOURCE="$WS_DOCS_NAME@$ref"
  else
    WS_CONF_SOURCE="$conf_dir"
  fi
  config_load_project "$conf_dir/project.conf"
  team_load "$conf_dir/team.conf"
  _ws_parse_repos
  _WS_READY=1
}

_ws_parse_repos() {
  local items item name alias
  WS_REPOS=()
  WS_ALIAS=()
  WS_REPO_ALIAS=()
  read -ra items <<<"$(cfg REPOS)"
  for item in "${items[@]}"; do
    name=${item%%:*}
    if [[ $item == *:* ]]; then alias=${item#*:}; else alias=$name; fi
    [[ $name =~ ^[A-Za-z0-9._-]+$ && $alias =~ ^[A-Za-z0-9._-]+$ ]] ||
      die "project.conf: entrada inválida en REPOS: '$item' (formato repo:alias)"
    [[ $name != "$WS_DOCS_NAME" ]] || die "project.conf: REPOS no debe incluir el repo de docs ($name)"
    [[ -z ${WS_ALIAS[$alias]+x} ]] || die "project.conf: alias duplicado en REPOS: '$alias'"
    [[ -z ${WS_REPO_ALIAS[$name]+x} ]] || die "project.conf: repo duplicado en REPOS: '$name'"
    WS_REPOS+=("$name")
    WS_ALIAS[$alias]=$name
    WS_REPO_ALIAS[$name]=$alias
  done
}

# ws_resolve_repo <alias|nombre|docs> → nombre del repo.
ws_resolve_repo() {
  local arg=$1
  if [[ -n ${WS_ALIAS[$arg]+x} ]]; then
    printf '%s' "${WS_ALIAS[$arg]}"
  elif [[ -n ${WS_REPO_ALIAS[$arg]+x} ]]; then
    printf '%s' "$arg"
  elif [[ $arg == docs || $arg == "$WS_DOCS_NAME" ]]; then
    printf '%s' "$WS_DOCS_NAME"
  else
    local avail=() n
    for n in "${WS_REPOS[@]}"; do avail+=("${WS_REPO_ALIAS[$n]}($n)"); done
    die "repo desconocido '$arg'. Disponibles: $(join_by ', ' "${avail[@]}")"
  fi
}

# ws_resolve_code_repo: como ws_resolve_repo pero rechaza docs.
ws_resolve_code_repo() {
  local name
  name=$(ws_resolve_repo "$1")
  [[ $name != "$WS_DOCS_NAME" ]] || die "'$1' es el repo de docs; acá va un repo de código"
  printf '%s' "$name"
}

ws_repo_path() { printf '%s/%s' "$WS_ROOT" "$1"; }

# Docs primero, después los repos de código.
ws_all_repos() { printf '%s\n' "$WS_DOCS_NAME" "${WS_REPOS[@]}"; }

# Plantilla: override del proyecto (<docs>/.relay/templates/) o la de relay.
ws_template() {
  local name=$1
  if [[ -n $WS_DOCS && -f $WS_DOCS/.relay/templates/$name ]]; then
    printf '%s' "$WS_DOCS/.relay/templates/$name"
  else
    printf '%s' "$RELAY_HOME/templates/$name"
  fi
}

ws_tracker_url() {
  local tpl ticket=$1
  tpl=$(cfg TRACKER_URL_TEMPLATE)
  if [[ -z $tpl ]]; then return 0; fi
  printf '%s' "${tpl//\{TICKET\}/$ticket}"
}
