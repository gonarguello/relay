# shellcheck shell=bash
# relay setup — crea <x>-docs/.relay/{project.conf,team.conf} en el workspace actual.

cmd_setup_usage() {
  cat <<'EOF'
Uso: relay setup [--docs <dir>] [--force]

Configura la carpeta actual como workspace de relay. Detecta el repo *-docs y los
repos git hermanos, y genera <x>-docs/.relay/project.conf y team.conf para revisar.
No commitea nada.

  --docs <dir>   repo de docs a usar (si hay más de un *-docs)
  --force        sobrescribe una configuración existente
EOF
}

cmd_setup() {
  local docs='' force=0
  while (($#)); do
    case $1 in
      -h | --help) cmd_setup_usage; return 0 ;;
      --docs) [[ $# -ge 2 ]] || die "--docs requiere un valor"; docs=$2; shift 2 ;;
      --docs=*) docs=${1#*=}; shift ;;
      --force) force=1; shift ;;
      *) die "argumento inesperado: $1" ;;
    esac
  done

  config_load_machine
  local root
  root=$(pwd -P)

  if [[ -z $docs ]]; then
    local candidates=() c
    for c in "$root"/*-docs; do
      if git_is_repo "$c"; then candidates+=("$c"); fi
    done
    ((${#candidates[@]} > 0)) || die "no encontré ningún repo *-docs en $root (¿estás en la raíz del workspace?)"
    ((${#candidates[@]} == 1)) || die "hay más de un *-docs; elegí uno con --docs"
    docs=${candidates[0]}
  else
    docs=$(cd "$docs" 2>/dev/null && pwd -P) || die "no existe $docs"
    [[ $(dirname "$docs") == "$root" ]] || die "el repo de docs tiene que estar en la raíz del workspace ($root)"
    git_is_repo "$docs" || die "$docs no es un repositorio git"
  fi

  local conf_dir="$docs/.relay"
  if [[ -f $conf_dir/project.conf && $force -ne 1 ]]; then
    die "ya existe $conf_dir/project.conf (usá --force para sobrescribir)"
  fi

  local docs_name prefix d name alias repos=()
  docs_name=$(basename "$docs")
  prefix=${docs_name%-docs}
  for d in "$root"/*/; do
    d=${d%/}
    name=$(basename "$d")
    [[ $name == "$docs_name" || $name == .* ]] && continue
    git_is_repo "$d" || continue
    alias=${name#"$prefix"-}
    [[ -n $alias ]] || alias=$name
    repos+=("$name:$alias")
  done

  # Rama base = la rama por defecto de origin (no la del checkout actual).
  local base
  base=$(git -C "$docs" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true)
  base=${base#origin/}
  if [[ -z $base ]]; then
    if git_remote_branch_exists "$docs" main || ! git_remote_branch_exists "$docs" master; then base=main; else base=master; fi
  fi

  mkdir -p "$conf_dir"
  render_template "$RELAY_HOME/templates/project.conf" \
    PROJECT "$(basename "$root")" \
    REPOS "$(join_by ' ' "${repos[@]}")" \
    BASE_BRANCH "$base" \
    >"$conf_dir/project.conf"
  if [[ ! -f $conf_dir/team.conf || $force -eq 1 ]]; then
    cp "$RELAY_HOME/templates/team.conf" "$conf_dir/team.conf"
  fi

  log_ok "workspace $(basename "$root") configurado"
  log_info "repos detectados: ${repos[*]:-ninguno}"
  log_info "revisá $conf_dir/project.conf y team.conf, y commitealos en $docs_name"
  relay_log "setup $(basename "$root") repos=${repos[*]:-}"
}
