# shellcheck shell=bash
# relay dispatch <TICKET> <repo> [agente] — delega la implementación al nodo remoto.

cmd_dispatch_usage() {
  cat <<'EOF'
Uso: relay dispatch <TICKET> <repo> [agente]

Pushea la rama del ticket (docs y repo) y encola la implementación en el nodo remoto
(REMOTE_MACHINE). El agente corre interactivo en un worktree aislado y aparece en
herdr-app, en el space relay-<workspace>.

  agente   adaptador a usar (default: DEFAULT_AGENT; validado contra ALLOWED_AGENTS)

Requiere: la rama del ticket en docs (relay init) y en el repo (relay branch), sin
cambios sin commitear.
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
  if ((${#args[@]} < 2 || ${#args[@]} > 3)); then
    cmd_dispatch_usage >&2
    exit 2
  fi
  local ticket=${args[0]} repo agent branch docs code docs_url repo_url
  ticket_valid "$ticket" || die "ticket inválido '$ticket' (formato: ABC-123)"
  ws_load
  repo=$(ws_resolve_code_repo "${args[1]}")
  agent=$(agent_resolve "${args[2]:-}" DEFAULT_AGENT)
  docs=$WS_DOCS
  code=$WS_ROOT/$repo

  # --- validación ---
  git_require_repo "$code"
  branch=$(ticket_branch_in_repo "$docs" "$ticket") ||
    die "$ticket no tiene rama en $WS_DOCS_NAME (relay init $ticket)"
  git_local_branch_exists "$code" "$branch" || git_remote_branch_exists "$code" "$branch" ||
    die "$repo no tiene la rama $branch (relay branch $ticket ${WS_REPO_ALIAS[$repo]})"
  git_has_origin "$docs" || die "$WS_DOCS_NAME no tiene remote origin"
  git_has_origin "$code" || die "$repo no tiene remote origin"
  local d
  for d in "$docs" "$code"; do
    if [[ $(git_current_branch "$d") == "$branch" ]]; then
      git_require_clean "$d"
    fi
  done
  remote_check

  # --- push ---
  local d_ref
  for d in "$docs" "$code"; do
    d_ref=$branch
    if ! git_local_branch_exists "$d" "$branch"; then continue; fi
    g "$d" push -q -u origin "$d_ref" || die "no pude pushear $branch en $(basename "$d")"
    log_ok "$(basename "$d"): $branch pusheada"
  done
  docs_url=$(g "$docs" remote get-url origin)
  repo_url=$(g "$code" remote get-url origin)

  # --- ventana + cola ---
  ensure_remote_space "$WS_NAME"
  local id
  id=$(remote_worker enqueue implement \
    "TICKET=$ticket" "WORKSPACE=$WS_NAME" "REPO=$repo" "BRANCH=$branch" "AGENT=$agent" \
    "DOCS_URL=$docs_url" "REPO_URL=$repo_url" ORIGIN=cli) ||
    die "no pude encolar el job en $(remote_machine)"
  log_ok "encolado $id: $ticket en $repo con $agent ($(remote_machine))"
  log_info "lo ves en herdr-app → space relay-$WS_NAME (o: relay status)"
  relay_log "dispatch $ticket repo=$repo agent=$agent job=$id"
  printf '%s\n' "$id"
}
