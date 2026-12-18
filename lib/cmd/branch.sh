# shellcheck shell=bash
# relay branch <TICKET> <repo…> — crea (o trae) la rama del ticket en repos de código.

cmd_branch_usage() {
  cat <<'EOF'
Uso: relay branch <TICKET> <repo…>

Crea la rama del ticket en los repos indicados, con el mismo tipo que tiene en docs
(feat/fix/…). Si la rama ya existe en origin, la trae. Valida todo antes de modificar
nada. No pushea.

Ejemplo: relay branch ACME-12 api web
EOF
}

cmd_branch() {
  local ticket='' args=() arg
  while (($#)); do
    case $1 in
      -h | --help) cmd_branch_usage; return 0 ;;
      -*) die "opción desconocida: $1" ;;
      *)
        if [[ -z $ticket ]]; then ticket=$1; else args+=("$1"); fi
        shift
        ;;
    esac
  done
  if [[ -z $ticket || ${#args[@]} -eq 0 ]]; then
    cmd_branch_usage >&2
    exit 2
  fi
  ticket_valid "$ticket" || die "ticket inválido '$ticket' (formato: ABC-123)"

  ws_load
  local repos=() name dir branch
  for arg in "${args[@]}"; do
    name=$(ws_resolve_code_repo "$arg")
    repos+=("$name")
  done

  git_fetch_or_die "$WS_DOCS"
  branch=$(ticket_branch_in_repo "$WS_DOCS" "$ticket") ||
    die "$ticket no tiene rama en $WS_DOCS_NAME; empezá con: relay init $ticket"

  for name in "${repos[@]}"; do
    dir=$WS_ROOT/$name
    git_require_repo "$dir"
    if [[ $(git_current_branch "$dir") != "$branch" ]]; then git_require_clean "$dir"; fi
  done
  for name in "${repos[@]}"; do
    git_fetch_or_die "$WS_ROOT/$name"
  done

  for name in "${repos[@]}"; do
    git_switch_ticket_branch "$WS_ROOT/$name" "$branch"
  done
  relay_log "branch $ticket branch=$branch repos=${repos[*]}"
}
