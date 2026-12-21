# shellcheck shell=bash
# relay sync — fetch de todos los repos, actualiza la base, limpia worktrees y lista ramas activas.

cmd_sync_usage() {
  cat <<'EOF'
Uso: relay sync [--no-gh]

Por cada repo del workspace (docs + REPOS):
  - git fetch --all --prune
  - actualiza la rama base por fast-forward (con checkout si estás parado en ella y
    el árbol está limpio; sin checkout si estás en otra rama). En el nodo remoto nunca
    toca el checkout: los clones pueden ser de otro agente y relay trabaja con origin
  - git worktree prune y borra worktrees de .worktrees/ ya mergeados: árbol limpio y
    (PR mergeado según gh, o rama remota inexistente con la punta contenida en la
    base). Nunca toca tickets con un job corriendo en esta máquina.
  - lista las ramas de tickets activas en origin (BRANCH_TYPES) con su PR
  - una vez por día, limpia el estado de relay (relay gc)

  --no-gh   no consulta PRs en GitHub
EOF
}

cmd_sync() {
  local use_gh=1
  while (($#)); do
    case $1 in
      -h | --help) cmd_sync_usage; return 0 ;;
      --no-gh) use_gh=0; shift ;;
      *) die "argumento inesperado: $1" ;;
    esac
  done
  ws_load
  if ! gh_enabled; then use_gh=0; fi

  local base repo dir cur before after res
  base=$(cfg BASE_BRANCH)
  local -a rows=()
  local -A pr_by_branch=()

  while IFS= read -r repo; do
    dir=$WS_ROOT/$repo
    if ! git_is_repo "$dir"; then
      log_warn "$repo: no está clonado en $dir"
      continue
    fi
    if ! git -C "$dir" fetch --all --prune --quiet 2>/dev/null; then
      log_warn "$repo: fetch falló; sigo con las refs locales"
    fi

    # PRs primero: la limpieza de worktrees los usa.
    pr_by_branch=()
    if ((use_gh)) && [[ $repo != "$WS_DOCS_NAME" ]]; then
      _sync_load_prs "$dir" pr_by_branch
    fi

    cur=$(git_current_branch "$dir")
    if [[ $cur == "$base" && $(cfg NODE) == remote ]]; then
      # en el nodo remoto los clones pueden ser de otro agente y relay trabaja con origin
      log_ok "$repo: fetch hecho (en el nodo remoto no toco el checkout)"
    elif [[ $cur == "$base" ]]; then
      if ! git_is_clean "$dir"; then
        log_warn "$repo: en $base con cambios sin commitear; no lo actualizo"
      elif git_remote_branch_exists "$dir" "$base"; then
        before=$(g "$dir" rev-parse HEAD)
        if g "$dir" merge -q --ff-only "origin/$base" 2>/dev/null; then
          after=$(g "$dir" rev-parse HEAD)
          if [[ $before == "$after" ]]; then log_ok "$repo: $base al día"; else log_ok "$repo: $base actualizada"; fi
        else
          log_warn "$repo: $base divergió de origin/$base; no la toco"
        fi
      fi
    else
      res=$(git_update_base_ref "$dir")
      case $res in
        updated) log_ok "$repo: $base actualizada (estás en ${cur:-HEAD detached})" ;;
        uptodate) log_ok "$repo: $base al día (estás en ${cur:-HEAD detached})" ;;
        diverged) log_warn "$repo: $base local divergió de origin/$base; no la toco" ;;
        missing) : ;;
      esac
    fi

    _sync_worktrees "$dir" "$repo" pr_by_branch

    local b ab pr
    while IFS= read -r b; do
      [[ -n $b ]] || continue
      ticket_valid "${b#*/}" || continue
      ab=$(git_ahead_behind "$dir" "origin/$b" "origin/$base")
      ab=${ab:-? ?}
      pr=${pr_by_branch[$b]:--}
      rows+=("$repo"$'\t'"$b"$'\t'"+${ab% *}/-${ab#* }"$'\t'"$pr")
    done < <(_sync_remote_ticket_branches "$dir")
  done < <(ws_all_repos)

  if ((${#rows[@]})); then
    printf '\n' >&2
    { printf 'REPO\tRAMA\tVS %s\tPR\n' "$base"; printf '%s\n' "${rows[@]}"; } | print_table
  else
    log_info "no hay ramas de tickets activas en origin"
  fi
  relay_log "sync ok"
  gc_maybe
}

_sync_remote_ticket_branches() {
  local dir=$1 t
  while IFS= read -r t; do
    git -C "$dir" for-each-ref --format='%(refname:strip=3)' "refs/remotes/origin/$t/"
  done < <(branch_types)
}

# shellcheck disable=SC2004 # nameref a array asociativo
# _sync_load_prs <dir> <nombre-assoc> → rama → "#n ESTADO [labels]" (el más nuevo gana).
_sync_load_prs() {
  local dir=$1 b num state labels
  local -n _out=$2
  while IFS=$'\t' read -r b num state labels; do
    [[ -n $b && -z ${_out[$b]+x} ]] || continue
    _out[$b]="#$num $state${labels:+ [$labels]}"
  done < <(gh_pr_lines "$dir")
}

_sync_worktrees() {
  local dir=$1 repo=$2 wt_root path branch base reason busy
  local -n _prs=$3
  wt_root=$WS_ROOT/.worktrees
  base=$(cfg BASE_BRANCH)
  g "$dir" worktree prune
  [[ -d $wt_root ]] || return 0
  busy=$(_queue_running_tickets 2>/dev/null || true)
  while IFS=$'\t' read -r path branch; do
    [[ $path == "$wt_root"/* && -n $branch ]] || continue
    # un job en curso puede tener worktrees todavía sin commits: no se tocan
    if grep -qxF "${branch#*/}" <<<"$busy"; then continue; fi
    reason=''
    if [[ ${_prs[$branch]:-} == *" MERGED"* ]]; then
      reason="PR mergeado"
    elif ! git_remote_branch_exists "$dir" "$branch" &&
      git_remote_branch_exists "$dir" "$base" &&
      g "$dir" merge-base --is-ancestor "refs/heads/$branch" "origin/$base" 2>/dev/null; then
      reason="rama remota borrada y contenida en $base"
    fi
    [[ -n $reason ]] || continue
    if ! git_is_clean "$path"; then
      log_warn "$repo: worktree $branch está mergeado pero tiene cambios; no lo borro ($path)"
      continue
    fi
    g "$dir" worktree remove "$path"
    rmdir "$(dirname "$path")" 2>/dev/null || true
    log_ok "$repo: worktree $branch eliminado ($reason)"
  done < <(git_worktrees "$dir")
}
