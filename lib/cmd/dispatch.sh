# shellcheck shell=bash
# relay dispatch <TICKET> [agente] — delega el ticket al nodo remoto.

cmd_dispatch_usage() {
  cat <<'EOF'
Uso: relay dispatch <TICKET> [agente]

Pushea la rama del ticket en docs (y en los repos de código donde ya exista) y encola
la implementación en el nodo remoto (REMOTE_MACHINE). El agente trabaja en un directorio
del ticket con un worktree de cada repo del workspace, decide qué repos tocar, y al
cerrar se pushean solo los repos donde commiteó.

  agente   adaptador a usar (default: DEFAULT_AGENT; validado contra ALLOWED_AGENTS)

Requiere: la rama del ticket en docs con su spec (relay init), sin cambios sin commitear.
EOF
}

cmd_dispatch() {
  local args=()
  while (($#)); do
    case $1 in
      -h | --help) cmd_dispatch_usage; return 0 ;;
      -*) die "opción desconocida: $1" ;;
      *) args+=("$1"); shift ;;
    esac
  done
  if ((${#args[@]} < 1 || ${#args[@]} > 2)); then
    cmd_dispatch_usage >&2
    exit 2
  fi
  local ticket=${args[0]} agent branch docs repo dir
  ticket_valid "$ticket" || die "ticket inválido '$ticket' (formato: ABC-123)"
  ws_load
  agent=$(agent_resolve "${args[1]:-}" DEFAULT_AGENT)
  docs=$WS_DOCS

  # --- validación (nada se modifica hasta acá) ---
  git_has_origin "$docs" || die "$WS_DOCS_NAME no tiene remote origin"
  branch=$(ticket_branch_in_repo "$docs" "$ticket") ||
    die "$ticket no tiene rama en $WS_DOCS_NAME (relay init $ticket)"
  local ref
  ref=$(git_best_ref "$docs" "$branch")
  git_path_exists_at "$docs" "$ref" "tickets/$ticket/spec.md" ||
    die "la rama $branch de $WS_DOCS_NAME no tiene tickets/$ticket/spec.md"
  # repos a pushear: docs + los de código que ya tengan la rama local
  local -a push_dirs=("$docs") url_pairs=()
  for repo in "${WS_REPOS[@]}"; do
    dir=$WS_ROOT/$repo
    if ! git_is_repo "$dir"; then
      log_warn "$repo no está clonado acá; el nodo remoto lo usa solo si ya lo tiene"
      continue
    fi
    if git_has_origin "$dir"; then url_pairs+=("$repo=$(g "$dir" remote get-url origin)"); fi
    if git_local_branch_exists "$dir" "$branch"; then push_dirs+=("$dir"); fi
  done
  local -A sync_state=()
  for dir in "${push_dirs[@]}"; do
    if [[ $(git_current_branch "$dir") == "$branch" ]]; then git_require_clean "$dir"; fi
    git_fetch "$dir" || die "no pude hacer fetch en $(basename "$dir")"
    sync_state[$dir]=$(git_branch_sync_state "$dir" "$branch")
    [[ ${sync_state[$dir]} != diverged ]] ||
      die "$(basename "$dir"): $branch local y origin/$branch divergieron; resolvelo antes de despachar"
  done
  remote_check

  # --- push (solo lo que está adelante de origin) ---
  for dir in "${push_dirs[@]}"; do
    case ${sync_state[$dir]} in
      new | ahead)
        git_push_branch "$dir" "$branch" || die "no pude pushear $branch en $(basename "$dir")"
        log_ok "$(basename "$dir"): $branch pusheada"
        ;;
      uptodate) log_ok "$(basename "$dir"): $branch ya está al día en origin" ;;
      behind) log_info "$(basename "$dir"): origin/$branch tiene commits que no están acá (se usa origin)" ;;
    esac
  done

  # --- ventana + cola ---
  ensure_remote_space "$WS_NAME"
  local id
  id=$(remote_worker enqueue implement \
    "TICKET=$ticket" "WORKSPACE=$WS_NAME" "BRANCH=$branch" "AGENT=$agent" \
    "DOCS_URL=$(g "$docs" remote get-url origin)" "REPO_URLS=$(join_by , "${url_pairs[@]}")" ORIGIN=cli) ||
    die "no pude encolar el job en $(remote_machine)"
  log_ok "encolado $id: $ticket con $agent ($(remote_machine)); el agente decide qué repos tocar"
  log_info "lo ves en herdr-app → space relay-$WS_NAME (o: relay status --remote)"
  relay_log "dispatch $ticket agent=$agent job=$id"
  printf '%s\n' "$id"
}
