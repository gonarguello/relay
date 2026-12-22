# shellcheck shell=bash
# relay init <TICKET> [repo…] [--type <tipo>] [--spec <archivo|->] [--no-checkout|--adopt] [--push]

cmd_init_usage() {
  cat <<'EOF'
Uso: relay init <TICKET> [repo…] [opciones]

Crea la rama <tipo>/<TICKET> en el repo de docs con tickets/<TICKET>/spec.md y, si se
indican repos, la misma rama en cada uno. Valida todo antes de modificar nada.

  --type <tipo>   uno de BRANCH_TYPES (default: el primero, normalmente feat)
  --spec <arch>   la spec ya escrita (archivo, o - para stdin) en lugar de la plantilla;
                  relay le agrega el frontmatter
  --no-checkout   no toca ningún checkout: crea la rama de docs con la spec aparte (para
                  tickets que se despachan o quedan para después). Sin repos ni --adopt
  --adopt         el trabajo en curso es de este ticket: los repos con cambios sin
                  commitear (o commits sin pushear en la base) pasan a la rama del ticket
                  con esos cambios
  --push          pushea la rama de docs (así se puede despachar también desde Telegram)

Ejemplos:
  relay init ACME-12 api web --type fix
  relay init ACME-13 --spec /tmp/ACME-13.md --no-checkout --push
EOF
}

cmd_init() {
  local ticket='' type='' spec_src='' no_checkout=0 adopt=0 push=0 args=() arg
  while (($#)); do
    case $1 in
      -h | --help) cmd_init_usage; return 0 ;;
      --type) [[ $# -ge 2 ]] || die "--type requiere un valor"; type=$2; shift 2 ;;
      --type=*) type=${1#*=}; shift ;;
      --spec) [[ $# -ge 2 ]] || die "--spec requiere un archivo (o -)"; spec_src=$2; shift 2 ;;
      --spec=*) spec_src=${1#*=}; shift ;;
      --no-checkout) no_checkout=1; shift ;;
      --adopt) adopt=1; shift ;;
      --push) push=1; shift ;;
      -?*) die "opción desconocida: $1" ;;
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
  if ((no_checkout)); then
    ((!adopt)) || die "--no-checkout y --adopt no van juntos"
    ((${#args[@]} == 0)) || die "con --no-checkout no se indican repos (el agente decide cuáles toca)"
  fi
  local spec_text=''
  if [[ -n $spec_src ]]; then spec_text=$(spec_read_source "$spec_src" | spec_body); fi

  ws_load
  type=$(ticket_type_resolve "$type")
  local branch="$type/$ticket" docs=$WS_DOCS base
  base=$(cfg BASE_BRANCH)

  # --- validación: nada se modifica hasta pasar todo esto ----------------------
  local repos=() name dir existing cur
  for arg in "${args[@]}"; do
    name=$(ws_resolve_code_repo "$arg")
    repos+=("$name")
  done
  # --adopt: repos con trabajo en curso (cambios sin commitear, o commits sin pushear en la base)
  local -a adopted=()
  local -A adopt_from=() adopt_reset=()
  if ((adopt)); then
    for name in "${WS_REPOS[@]}"; do
      dir=$WS_ROOT/$name
      git_is_repo "$dir" || continue
      cur=$(git_current_branch "$dir")
      [[ -n $cur ]] || die "$name no está en ninguna rama (HEAD suelto); resolvelo a mano"
      local ahead=0
      if [[ $cur == "$base" ]] && git_remote_branch_exists "$dir" "$base"; then
        ahead=$(g "$dir" rev-list --count "origin/$base..$base")
      fi
      if git_is_clean "$dir" && ((ahead == 0)); then continue; fi
      if [[ $cur != "$base" ]] && ticket_valid "${cur#*/}" && branch_types | grep -qx "${cur%%/*}"; then
        [[ ${cur#*/} == "$ticket" ]] || die "$name tiene trabajo en $cur, que es de otro ticket: no lo adopto"
      fi
      adopted+=("$name")
      adopt_from[$name]=$cur
      if ((ahead > 0)); then adopt_reset[$name]=1; fi
    done
  fi
  local -a check_dirs=()
  for name in "${repos[@]}"; do
    [[ -n ${adopt_from[$name]:-} ]] || check_dirs+=("$WS_ROOT/$name")
  done
  if ((!no_checkout)); then check_dirs=("$docs" "${check_dirs[@]}"); fi
  for dir in "${check_dirs[@]}"; do
    git_require_repo "$dir"
    git_require_clean "$dir"
  done
  git_require_repo "$docs"
  for dir in "$docs" "${repos[@]/#/$WS_ROOT/}" "${adopted[@]/#/$WS_ROOT/}"; do
    git_fetch_or_die "$dir"
  done
  if existing=$(ticket_branch_in_repo "$docs" "$ticket"); then
    die "$WS_DOCS_NAME ya tiene la rama $existing para $ticket (para actualizar la spec: relay spec $ticket <archivo>; para trabajarlo acá: relay branch $ticket)"
  fi
  for name in "${repos[@]}" "${adopted[@]}"; do
    if existing=$(ticket_branch_in_repo "$WS_ROOT/$name" "$ticket"); then
      [[ ${adopt_from[$name]:-} == "$existing" ]] && continue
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

  # --- contenido de la spec -------------------------------------------------------
  local rel="tickets/$ticket/spec.md" content='' msg tracker_url repos_md
  tracker_url=$(ws_tracker_url "$ticket")
  if ((${#repos[@]} + ${#adopted[@]})); then
    repos_md=$(printf -- '- %s\n' "${repos[@]}" "${adopted[@]}" | awk 'NF && !seen[$0]++')
  else
    repos_md='- (a definir)'
  fi
  if ((!reuse)) || [[ -n $spec_text ]]; then
    content=$(render_template "$(ws_template spec.md)" \
      TICKET "$ticket" \
      BRANCH "$branch" \
      PROJECT "$(cfg PROJECT "$WS_NAME")" \
      DATE "$(date +%Y-%m-%d)" \
      TRACKER "$(cfg TRACKER)" \
      TRACKER_URL "${tracker_url:-—}" \
      REPOS "$repos_md")
    if [[ -n $spec_text ]]; then
      spec_title_check "$spec_text"
      content=$(spec_compose "$(spec_frontmatter <<<"$content")" "$spec_text")
      msg="docs($ticket): spec"
    else
      msg="docs($ticket): spec inicial"
    fi
  fi

  # --- ejecución ----------------------------------------------------------------
  if ((no_checkout)); then
    local start=$base
    if git_remote_branch_exists "$docs" "$base"; then start=origin/$base; fi
    g "$docs" branch -q --no-track "$branch" "$start"
    if [[ -n $content ]]; then docs_worktree_commit "$docs" "$branch" "$rel" "$content" "$msg"; fi
    log_ok "$WS_DOCS_NAME: rama $branch con $rel (sin tocar tu checkout)"
  else
    git_checkout_base_updated "$docs"
    g "$docs" checkout -q -b "$branch"
    if [[ -n $content ]]; then
      mkdir -p "$docs/tickets/$ticket"
      printf '%s\n' "$content" >"$docs/$rel"
      g "$docs" add "$rel"
      g "$docs" commit -q -m "$msg"
    fi
    if ((reuse)) && [[ -z $spec_text ]]; then
      log_ok "$WS_DOCS_NAME: rama $branch con la spec que ya estaba en $base ($rel)"
    else
      log_ok "$WS_DOCS_NAME: rama $branch con $rel"
    fi
  fi

  for name in "${adopted[@]}"; do
    dir=$WS_ROOT/$name
    cur=${adopt_from[$name]}
    if [[ $cur != "$branch" ]]; then g "$dir" checkout -q -b "$branch"; fi
    if [[ -n ${adopt_reset[$name]:-} ]]; then
      # los commits sin pushear ya están en la rama del ticket: la base vuelve a origin
      g "$dir" branch -f "$base" "origin/$base"
    fi
    if [[ $cur == "$base" ]]; then
      log_ok "$name: $branch con tu trabajo en curso"
    else
      log_ok "$name: $branch con tu trabajo en curso (parte de $cur)"
    fi
  done
  if ((adopt)) && ((${#adopted[@]} == 0)); then log_warn "no encontré trabajo en curso en los repos de código"; fi
  for name in "${repos[@]}"; do
    [[ -n ${adopt_from[$name]:-} ]] || git_switch_ticket_branch "$WS_ROOT/$name" "$branch"
  done

  if ((push)); then
    git_push_branch "$docs" "$branch" || die "no pude pushear $branch en $WS_DOCS_NAME (la rama quedó local)"
    log_ok "$WS_DOCS_NAME: $branch pusheada"
  fi

  relay_log "init $ticket branch=$branch repos=${repos[*]:-} adopted=${adopted[*]:-} no-checkout=$no_checkout"
  if [[ -z $spec_text ]] && ((!reuse)); then
    log_info "siguiente paso: completá la spec con tu agente (skill relay): $docs/$rel"
  elif ((reuse)) && [[ -z $spec_text ]]; then
    log_info "siguiente paso: revisá la spec (es de un ticket de seguimiento) y despachalo: $docs/$rel"
  fi
  if ((!no_checkout)) && ((${#repos[@]} + ${#adopted[@]} == 0)); then
    log_info "para trabajar en un repo: relay branch $ticket <repo…>"
  fi
}
