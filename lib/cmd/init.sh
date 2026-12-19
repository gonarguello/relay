# shellcheck shell=bash
# relay init <TICKET> [repo…] [--type <tipo>]

cmd_init_usage() {
  cat <<'EOF'
Uso: relay init <TICKET> [repo…] [--type <tipo>]

Crea la rama <tipo>/<TICKET> en el repo de docs con tickets/<TICKET>/spec.md
(desde la plantilla) y, si se indican repos, la misma rama en cada uno.
Valida todo antes de modificar nada. No pushea.

  --type <tipo>   uno de BRANCH_TYPES (default: el primero, normalmente feat)

Ejemplo: relay init ACME-12 api web --type fix
EOF
}

cmd_init() {
  local ticket='' type='' args=() arg
  while (($#)); do
    case $1 in
      -h | --help) cmd_init_usage; return 0 ;;
      --type) [[ $# -ge 2 ]] || die "--type requiere un valor"; type=$2; shift 2 ;;
      --type=*) type=${1#*=}; shift ;;
      -*) die "opción desconocida: $1" ;;
      *)
        if [[ -z $ticket ]]; then ticket=$1; else args+=("$1"); fi
        shift
        ;;
    esac
  done
  if [[ -z $ticket ]]; then
    cmd_init_usage >&2
    exit 2
  fi
  ticket_valid "$ticket" || die "ticket inválido '$ticket' (formato: ABC-123)"

  ws_load
  type=$(ticket_type_resolve "$type")
  local branch="$type/$ticket" docs=$WS_DOCS base
  base=$(cfg BASE_BRANCH)

  # --- validación: nada se modifica hasta pasar todo esto ----------------------
  local repos=() name dir existing
  for arg in "${args[@]}"; do
    name=$(ws_resolve_code_repo "$arg")
    repos+=("$name")
  done
  for dir in "$docs" "${repos[@]/#/$WS_ROOT/}"; do
    git_require_repo "$dir"
    git_require_clean "$dir"
  done
  for dir in "$docs" "${repos[@]/#/$WS_ROOT/}"; do
    git_fetch_or_die "$dir"
  done
  if existing=$(ticket_branch_in_repo "$docs" "$ticket"); then
    die "$WS_DOCS_NAME ya tiene la rama $existing para $ticket (para sumar repos: relay branch $ticket <repo>)"
  fi
  for name in "${repos[@]}"; do
    if existing=$(ticket_branch_in_repo "$WS_ROOT/$name" "$ticket"); then
      die "$name ya tiene la rama $existing para $ticket pero docs no; revisalo a mano"
    fi
  done
  # un ticket de seguimiento (followup) ya tiene su spec en la base: se reusa
  local reuse=0
  if git_path_exists_at "$docs" "origin/$base" "tickets/$ticket/spec.md" ||
    git_path_exists_at "$docs" "$base" "tickets/$ticket/spec.md"; then
    reuse=1
  elif git_path_exists_at "$docs" "origin/$base" "tickets/$ticket" ||
    git_path_exists_at "$docs" "$base" "tickets/$ticket"; then
    die "tickets/$ticket ya existe en $base de $WS_DOCS_NAME (sin spec.md)"
  fi

  # --- ejecución ----------------------------------------------------------------
  git_checkout_base_updated "$docs"
  g "$docs" checkout -q -b "$branch"

  local spec_dir="$docs/tickets/$ticket" tracker_url repos_md
  tracker_url=$(ws_tracker_url "$ticket")
  if ((${#repos[@]})); then
    repos_md=$(printf -- '- %s\n' "${repos[@]}")
  else
    repos_md='- (a definir)'
  fi
  if ((reuse)); then
    log_ok "$WS_DOCS_NAME: rama $branch con la spec que ya estaba en $base (tickets/$ticket/spec.md)"
  else
    mkdir -p "$spec_dir"
    render_template "$(ws_template spec.md)" \
      TICKET "$ticket" \
      BRANCH "$branch" \
      PROJECT "$(cfg PROJECT "$WS_NAME")" \
      DATE "$(date +%Y-%m-%d)" \
      TRACKER "$(cfg TRACKER)" \
      TRACKER_URL "${tracker_url:-—}" \
      REPOS "$repos_md" \
      >"$spec_dir/spec.md"
    g "$docs" add "tickets/$ticket/spec.md"
    g "$docs" commit -q -m "docs($ticket): spec inicial"
    log_ok "$WS_DOCS_NAME: rama $branch con tickets/$ticket/spec.md"
  fi

  for name in "${repos[@]}"; do
    git_switch_ticket_branch "$WS_ROOT/$name" "$branch"
  done

  relay_log "init $ticket branch=$branch repos=${repos[*]:-}"
  if ((reuse)); then
    log_info "siguiente paso: revisá la spec (es de un ticket de seguimiento) y despachalo: $spec_dir/spec.md"
  else
    log_info "siguiente paso: completá la spec con tu agente (skill relay-spec): $spec_dir/spec.md"
  fi
  if ((${#repos[@]} == 0)); then
    log_info "cuando el plan esté listo: relay branch $ticket <repo…>"
  fi
}
