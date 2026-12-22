# shellcheck shell=bash
# relay spec <TICKET> [<archivo>|-] — muestra o reemplaza la spec de un ticket.

cmd_spec_usage() {
  cat <<'EOF'
Uso: relay spec <TICKET> [<archivo>|-]

Sin archivo, imprime la spec del ticket (de su rama en docs, local o de origin).

Con archivo (o - para stdin), reemplaza la spec por ese texto: conserva el frontmatter,
commitea en la rama del ticket (aunque docs esté en otra rama, sin tocar el checkout) y,
si la rama ya está en origin, la pushea. Para cuando el alcance cambia después de
relay init.
EOF
}

cmd_spec() {
  local ticket='' src=''
  while (($#)); do
    case $1 in
      -h | --help) cmd_spec_usage; return 0 ;;
      -?*) die "opción desconocida: $1" ;;
      *)
        if [[ -z $ticket ]]; then ticket=$1
        elif [[ -z $src ]]; then src=$1
        else die "argumento inesperado: $1"
        fi
        shift
        ;;
    esac
  done
  if [[ -z $ticket ]]; then
    cmd_spec_usage >&2
    exit 2
  fi
  ticket_valid "$ticket" || die "ticket inválido '$ticket' (formato: ABC-123)"
  local text=''
  if [[ -n $src ]]; then text=$(spec_read_source "$src" | spec_body); fi

  ws_load
  local docs=$WS_DOCS branch ref rel="tickets/$ticket/spec.md"
  git_fetch "$docs" || log_warn "no pude hacer fetch en $WS_DOCS_NAME: uso lo que hay acá"
  branch=$(ticket_branch_in_repo "$docs" "$ticket") ||
    die "$ticket no tiene rama en $WS_DOCS_NAME (relay init $ticket --spec <archivo>)"

  if [[ -z $src ]]; then
    ref=$(git_best_ref "$docs" "$branch")
    git -C "$docs" show "$ref:$rel" 2>/dev/null || die "la rama $branch no tiene $rel"
    return 0
  fi

  # --- la rama local al día con origin (solo fast-forward) ---
  local state checked_out=0
  if [[ $(git_current_branch "$docs") == "$branch" ]]; then checked_out=1; fi
  if ! git_local_branch_exists "$docs" "$branch"; then
    g "$docs" branch -q --track "$branch" "origin/$branch"
  fi
  state=$(git_branch_sync_state "$docs" "$branch")
  case $state in
    diverged) die "$branch local y origin/$branch divergieron en $WS_DOCS_NAME; resolvelo antes" ;;
    behind)
      if ((checked_out)); then
        g "$docs" merge -q --ff-only "origin/$branch" || die "no pude traer origin/$branch en $WS_DOCS_NAME"
      else
        g "$docs" branch -q -f "$branch" "origin/$branch"
      fi
      ;;
  esac

  # --- escribir y commitear ---
  local fm content msg="docs($ticket): actualiza la spec"
  fm=$(git -C "$docs" show "refs/heads/$branch:$rel" 2>/dev/null | spec_frontmatter || true)
  spec_title_check "$text"
  content=$(spec_compose "$fm" "$text")
  local before
  before=$(g "$docs" rev-parse "refs/heads/$branch")
  if ((checked_out)); then
    mkdir -p "$docs/tickets/$ticket"
    printf '%s\n' "$content" >"$docs/$rel"
    g "$docs" add -- "$rel"
    if ! g "$docs" diff --cached --quiet -- "$rel"; then g "$docs" commit -q -m "$msg" -- "$rel"; fi
  else
    docs_worktree_commit "$docs" "$branch" "$rel" "$content" "$msg"
  fi
  if [[ $(g "$docs" rev-parse "refs/heads/$branch") == "$before" ]]; then
    log_ok "la spec de $ticket ya tenía ese texto: nada que commitear"
  else
    log_ok "$WS_DOCS_NAME: spec de $ticket actualizada en $branch"
  fi
  if git_remote_branch_exists "$docs" "$branch" && [[ $(git_branch_sync_state "$docs" "$branch") == ahead ]]; then
    git_push_branch "$docs" "$branch" || die "no pude pushear $branch en $WS_DOCS_NAME (el commit quedó local)"
    log_ok "$WS_DOCS_NAME: $branch pusheada"
  fi
  relay_log "spec $ticket branch=$branch"
}
