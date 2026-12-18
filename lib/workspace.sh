# shellcheck shell=bash
# Descubrimiento del workspace: carpeta que contiene <x>-docs/.relay/project.conf
# y los repos de código declarados en REPOS ("repo:alias ...").

if [[ -n ${_RELAY_WORKSPACE_LOADED:-} ]]; then return 0; fi
_RELAY_WORKSPACE_LOADED=1

# shellcheck disable=SC2034 # globales del workspace, usados por los comandos
WS_ROOT='' WS_NAME='' WS_DOCS='' WS_DOCS_NAME=''
declare -ga WS_REPOS=()          # repos de código, en orden de REPOS
declare -gA WS_ALIAS=()          # alias → repo
declare -gA WS_REPO_ALIAS=()     # repo → alias

# ws_find_root [dir] — sube desde dir buscando un *-docs con .relay/project.conf.
# Setea WS_ROOT y WS_DOCS. RELAY_WORKSPACE_ROOT fuerza la raíz.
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
      if [[ -f $c/.relay/project.conf ]]; then found+=("$c"); fi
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
ws_load() {
  if [[ -n ${_WS_READY:-} ]]; then return 0; fi
  config_load_machine
  ws_find_root "${1:-$PWD}" ||
    die "no estás dentro de un workspace de relay (no hay <proyecto>-docs/.relay/project.conf en ${1:-$PWD} ni en sus carpetas padre). Para configurarlo: relay setup"
  # shellcheck disable=SC2034
  WS_NAME=$(basename "$WS_ROOT")
  WS_DOCS_NAME=$(basename "$WS_DOCS")
  config_load_project "$WS_DOCS/.relay/project.conf"
  team_load "$WS_DOCS/.relay/team.conf"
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
