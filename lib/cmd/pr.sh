# shellcheck shell=bash
# relay pr [TICKET] [--self | --reviewer <alias>] — abre los PRs del ticket y arranca el review.

cmd_pr_usage() {
  cat <<'EOF'
Uso: relay pr [TICKET] [--self | --reviewer <alias>]

Abre un PR por cada repo de código con trabajo del ticket (rama en origin con commits sobre
la base), con links cruzados entre ellos y a la spec, y arranca el review en el nodo remoto:

  --self             review automático: un agente revisa contra spec.md, otro corrige, hasta
                     MAX_REVIEW_ROUNDS rondas; al aprobar mergea (default si REVIEW_MODE=self)
  --reviewer <alias> review de una persona de team.conf (REVIEW_MODE=other)

Antes pushea las ramas del ticket que estén adelantadas. Requiere: sin cambios sin commitear,
sin trabajo de otra máquina sin traer (relay-wip/<T>) y sin un job del ticket en curso.
Si los PRs ya existen, los reutiliza (actualiza body y labels) y reinicia el review.

  TICKET   default: la rama actual de docs
EOF
}

cmd_pr() {
  local ticket='' mode='' reviewer='' handle=''
  while (($#)); do
    case $1 in
      -h | --help) cmd_pr_usage; return 0 ;;
      --self) mode=self; shift ;;
      --reviewer) reviewer=${2:-}; mode=other; shift 2 || die "falta el valor de --reviewer" ;;
      -*) die "opción desconocida: $1" ;;
      *) [[ -z $ticket ]] || die "argumento inesperado: $1"; ticket=$1; shift ;;
    esac
  done
  ws_load
  if [[ -z $ticket ]]; then
    ticket=$(ticket_from_context) || die "no pude inferir el ticket: pasalo como argumento"
  fi
  ticket_valid "$ticket" || die "ticket inválido: $ticket"
  [[ -n $mode ]] || mode=$(cfg REVIEW_MODE)
  case $mode in
    self) ;;
    other)
      [[ -n $reviewer ]] || die "REVIEW_MODE=other: pasá --reviewer <alias> (o --self)"
      handle=$(team_handle "$reviewer")
      ;;
    *) die "REVIEW_MODE inválido: $mode (self | other)" ;;
  esac
  gh_enabled || die "relay pr necesita gh (y RELAY_NO_GH vacío)"
  [[ $(cfg NODE) == local ]] || die "relay pr se corre en la máquina local"

  # --- validación (nada se modifica hasta acá) ---
  local docs=$WS_DOCS branch dir repo st base max
  base=$(cfg BASE_BRANCH)
  max=$(cfg_int MAX_REVIEW_ROUNDS)
  ((max >= 1)) || die "MAX_REVIEW_ROUNDS tiene que ser >= 1"
  git_fetch "$docs" || die "no pude hacer fetch en $WS_DOCS_NAME"
  branch=$(ticket_branch_in_repo "$docs" "$ticket") || die "$ticket no tiene rama en $WS_DOCS_NAME"
  git_path_exists_at "$docs" "$(git_best_ref "$docs" "$branch")" "tickets/$ticket/spec.md" ||
    die "la rama $branch de $WS_DOCS_NAME no tiene tickets/$ticket/spec.md"
  local -a dirs=("$docs") push=()
  local -a url_pairs=()
  for repo in "${WS_REPOS[@]}"; do
    dir=$WS_ROOT/$repo
    git_is_repo "$dir" || continue
    git_has_origin "$dir" || continue
    git_fetch "$dir" || die "no pude hacer fetch en $repo"
    url_pairs+=("$repo=$(g "$dir" remote get-url origin)")
    dirs+=("$dir")
  done
  for dir in "${dirs[@]}"; do
    repo=$(basename "$dir")
    if git_remote_branch_exists "$dir" "relay-wip/$ticket"; then
      die "$repo: hay trabajo sin commitear de otra máquina (origin/relay-wip/$ticket): traelo con relay switch-local o relay resume y commitealo"
    fi
    git_local_branch_exists "$dir" "$branch" || continue
    if [[ $(git_current_branch "$dir") == "$branch" ]]; then git_require_clean "$dir"; fi
    st=$(git_branch_sync_state "$dir" "$branch")
    case $st in
      diverged) die "$repo: $branch local y origin/$branch divergieron; resolvelo antes del PR" ;;
      new | ahead) push+=("$dir") ;;
    esac
  done
  remote_check
  local active
  active=$(remote_active "$ticket")
  [[ -z $active ]] || die "$ticket tiene un job en $(remote_machine) ($active): esperá que termine"

  # --- push ---
  for dir in "${push[@]}"; do
    git_push_branch "$dir" "$branch" || die "no pude pushear $branch en $(basename "$dir")"
    g "$dir" fetch -q origin "$branch" 2>/dev/null || true
    log_ok "$(basename "$dir"): $branch pusheada"
  done
  git_remote_branch_exists "$docs" "$branch" || die "$WS_DOCS_NAME: $branch no está en origin"

  # --- repos con trabajo del ticket en origin ---
  local -a prs=() slugs=() repos=()
  local slug n
  for dir in "${dirs[@]:1}"; do
    repo=$(basename "$dir")
    git_remote_branch_exists "$dir" "$branch" || continue
    n=$(g "$dir" rev-list --count "origin/$base..origin/$branch" 2>/dev/null || echo 0)
    ((n > 0)) || continue
    slug=$(gh_repo_slug "$dir") || die "$repo: origin no es un repo de GitHub ($(g "$dir" remote get-url origin))"
    repos+=("$repo") slugs+=("$slug")
  done
  ((${#repos[@]})) || die "ningún repo de código tiene commits de $ticket en origin/$branch"

  # --- PRs ---
  local spec title body i labels_add
  spec=$(g "$docs" show "origin/$branch:tickets/$ticket/spec.md")
  title=$(pr_title "$ticket" "$spec")
  body=$(mktemp "${TMPDIR:-/tmp}/relay-pr.XXXXXX")
  local -a urls=() created=()
  for i in "${!repos[@]}"; do
    gh_ensure_labels "${slugs[$i]}" || die "${slugs[$i]}: no pude crear los labels de relay (¿permisos?)"
    n=$(gh_pr_open_for "${slugs[$i]}" "$branch")
    if [[ -n $n ]]; then
      created+=(0)
    else
      pr_body "$ticket" "$spec" "$branch" "$mode" "$handle" "$max" >"$body"
      n=$(gh_pr_create "${slugs[$i]}" "$base" "$branch" "$title" "$body" relay) ||
        die "${repos[$i]}: gh no pudo crear el PR"
      created+=(1)
    fi
    prs+=("${repos[$i]}:$n")
    urls+=("https://github.com/${slugs[$i]}/pull/$n")
  done
  # body definitivo (con los links a todos los PRs del ticket) y labels
  if [[ $mode == self ]]; then labels_add=relay:reviewing; else labels_add=relay:waiting-review; fi
  for i in "${!repos[@]}"; do
    pr_body "$ticket" "$spec" "$branch" "$mode" "$handle" "$max" "${urls[@]}" >"$body"
    gh_pr_body "${slugs[$i]}" "${prs[$i]#*:}" "$body" || log_warn "${repos[$i]}: no pude actualizar el body"
    gh_pr_labels "${slugs[$i]}" "${prs[$i]#*:}" +relay "+$labels_add" -relay:need-input -relay:manual \
      "$([[ $mode == self ]] && echo -relay:waiting-review || echo -relay:reviewing)" ||
      log_warn "${repos[$i]}: no pude poner los labels"
    if [[ $mode == other ]]; then
      gh_pr_add_reviewer "${slugs[$i]}" "${prs[$i]#*:}" "$handle" || log_warn "${repos[$i]}: no pude pedir review a $handle"
    fi
    if ((created[i])); then log_ok "PR abierto: ${urls[$i]}"; else log_ok "PR existente: ${urls[$i]}"; fi
  done
  rm -f "$body"

  # --- review en el nodo remoto ---
  ensure_remote_space "$WS_NAME"
  local out
  out=$(remote_worker review-start --mode "$mode" --max "$max" ${handle:+--reviewer "$handle"} \
    "TICKET=$ticket" "WORKSPACE=$WS_NAME" "BRANCH=$branch" \
    "DOCS_URL=$(g "$docs" remote get-url origin)" "REPO_URLS=$(join_by , "${url_pairs[@]}")" \
    "PR=$(join_by , "${prs[@]}")") || die "no pude arrancar el review en $(remote_machine)"
  if [[ $mode == self ]]; then
    log_ok "review automático en $(remote_machine): ronda 1/$max ($out)"
    log_info "lo ves en herdr-app → space relay-$WS_NAME; al aprobar se mergea solo"
  else
    log_ok "review pedido a $reviewer (@$handle); relay sigue el PR"
  fi
  relay_log "pr $ticket mode=$mode prs=$(join_by , "${prs[@]}")"
  printf '%s\n' "${urls[@]}"
}

# pr_title <T> <spec> → "<T>: <título de la spec>"
pr_title() {
  local t=$1 h
  h=$(sed -n 's/^# //p' <<<"$2" | head -1)
  h=${h#"$t"}
  h=$(sed -E 's/^[[:space:]]*[—:-][[:space:]]*//' <<<"$h")
  if [[ -z $h || $h == *'<título>'* ]]; then printf '%s' "$t"; else printf '%s: %s' "$t" "$h"; fi
}

# pr_body <T> <spec> <rama> <modo> <handle> <max> [url…]
pr_body() {
  local t=$1 spec=$2 branch=$3 mode=$4 handle=$5 max=$6 tracker docs_slug spec_link u
  shift 6
  tracker=$(ws_tracker_url "$t")
  spec_link="tickets/$t/spec.md"
  if docs_slug=$(gh_repo_slug "$WS_DOCS" 2>/dev/null); then
    spec_link="[tickets/$t/spec.md](https://github.com/$docs_slug/blob/$branch/tickets/$t/spec.md)"
  fi
  printf '<!-- relay ticket=%s -->\n' "$t"
  printf '**Ticket:** %s · **Spec:** %s\n\n' "${tracker:+[$t]($tracker)}${tracker:-$t}" "$spec_link"
  if (($#)); then
    printf '**PRs del ticket:**\n'
    for u in "$@"; do printf -- '- %s\n' "$u"; done
    printf '\n'
  fi
  if [[ $mode == self ]]; then
    printf '**Review:** automático de relay (hasta %s rondas). Se mergea al aprobar.\n\n' "$max"
  else
    printf '**Review:** @%s\n\n' "$handle"
  fi
  printf -- '---\n\n'
  # la spec sin el frontmatter, con un tope para el límite de GitHub
  awk 'NR == 1 && /^---$/ { fm = 1; next } fm && /^---$/ { fm = 0; next } !fm' <<<"$spec" | head -c 60000
}
