# shellcheck shell=bash
# relay finish ok|parked|failed ["resumen"] — lo llama el agente al terminar su tarea.

cmd_finish_usage() {
  cat <<'EOF'
Uso: relay finish ok|parked|failed ["resumen"]

Lo ejecuta el agente cuando termina, desde el directorio del ticket o desde cualquiera
de sus repos. Recorre los repos de código del ticket y trabaja solo con los que tienen
cambios (commits nuevos respecto de la base o archivos sin commitear):

  ok       valida cada repo tocado (VALIDATE_<NIVEL>_<alias> o VALIDATE_<NIVEL>),
           commitea restos y pushea; después pushea los docs del ticket
  parked   commitea el WIP y pushea, sin validar; el ticket espera una respuesta
  failed   commitea lo que haya y pushea, sin validar; el humano revisa

Si una validación falla con `ok`, sale con error sin commitear ni pushear nada:
corregí y volvé a correrlo.
EOF
}

# _finish_ticket → ticket desde RELAY_TICKET, la rama del repo actual, el directorio del
# ticket (.worktrees/<T>) o, en la raíz del workspace, la rama actual de docs.
# Requiere ws_load.
_finish_ticket() {
  local top branch base
  if [[ -n ${RELAY_TICKET:-} ]]; then printf '%s' "$RELAY_TICKET"; return 0; fi
  if top=$(git rev-parse --show-toplevel 2>/dev/null); then
    branch=$(git_current_branch "$top")
    if ticket_valid "${branch#*/}"; then printf '%s' "${branch#*/}"; return 0; fi
  fi
  base=$(basename "$PWD")
  if [[ $(basename "$(dirname "$PWD")") == .worktrees ]] && ticket_valid "$base"; then
    printf '%s' "$base"
    return 0
  fi
  branch=$(git_current_branch "$WS_DOCS")
  if ticket_valid "${branch#*/}"; then printf '%s' "${branch#*/}"; return 0; fi
  return 1
}

# ¿El repo tiene trabajo propio del ticket? (cambios sin commitear o commits sobre la base)
_finish_touched() {
  local dir=$1 base n
  base=$(cfg BASE_BRANCH)
  git_is_clean "$dir" || return 0
  git_remote_branch_exists "$dir" "$base" || return 0
  n=$(g "$dir" rev-list --count "origin/$base..HEAD" 2>/dev/null || echo 0)
  ((n > 0))
}

cmd_finish() {
  local result=${1:-} summary=${2:-}
  case $result in
    -h | --help) cmd_finish_usage; return 0 ;;
    ok) result=finished ;;
    parked | failed) ;;
    *) cmd_finish_usage >&2; exit 2 ;;
  esac

  local ticket
  ws_load "$PWD"
  ticket=$(_finish_ticket) || die "no pude determinar el ticket: corré relay finish desde el directorio del ticket"
  ticket_valid "$ticket" || die "ticket inválido: $ticket"

  # --- dónde están los repos del ticket: directorio del ticket (remoto) o el workspace ---
  local tdir="$WS_ROOT/.worktrees/$ticket" docs='' repo dir branch=''
  local -a code_dirs=()
  if [[ -d $tdir ]]; then
    if [[ -d $tdir/$WS_DOCS_NAME ]]; then docs=$tdir/$WS_DOCS_NAME; fi
    for repo in "${WS_REPOS[@]}"; do
      if [[ -d $tdir/$repo ]]; then code_dirs+=("$tdir/$repo"); fi
    done
  else
    branch=$(ticket_branch_in_repo "$WS_DOCS" "$ticket" 2>/dev/null || true)
    if [[ -n $branch && $(git_current_branch "$WS_DOCS") == "$branch" ]]; then docs=$WS_DOCS; fi
    for repo in "${WS_REPOS[@]}"; do
      dir=$WS_ROOT/$repo
      if git_is_repo "$dir" && [[ $(git_current_branch "$dir") == */"$ticket" ]]; then code_dirs+=("$dir"); fi
    done
  fi
  if [[ -n $docs ]]; then branch=$(git_current_branch "$docs"); fi

  local -a touched=()
  for dir in "${code_dirs[@]}"; do
    [[ $(git_current_branch "$dir") == */"$ticket" ]] || die "$(basename "$dir") no está en la rama del ticket"
    if _finish_touched "$dir"; then touched+=("$dir"); fi
  done
  if ((${#touched[@]} == 0)); then
    log_warn "ningún repo de código tiene cambios para $ticket"
  fi

  # --- 1. validación de todos los repos tocados antes de modificar nada ---
  if [[ $result == finished ]]; then
    local level cmd alias
    level=$(cfg VALIDATION_LEVEL)
    for dir in "${touched[@]}"; do
      repo=$(basename "$dir")
      alias=${WS_REPO_ALIAS[$repo]:-$repo}
      cmd=$(cfg "VALIDATE_${level^^}_$alias")
      [[ -n $cmd ]] || cmd=$(cfg "VALIDATE_${level^^}")
      if [[ -z $cmd ]]; then
        log_warn "$repo: no hay VALIDATE_${level^^}_$alias ni VALIDATE_${level^^}; no se valida"
        continue
      fi
      log_info "$repo: validando ($level): $cmd"
      (cd "$dir" && bash -c "$cmd") ||
        die "$repo: la validación falló; corregí y volvé a correr: relay finish ok"
      log_ok "$repo: validación ok"
    done
  fi

  # --- 2. código: commit de restos + push de cada repo tocado ---
  local -a pushed=()
  for dir in "${touched[@]}"; do
    repo=$(basename "$dir")
    if ! git_is_clean "$dir"; then
      g "$dir" add -A
      g "$dir" commit -q -m "chore($ticket): cambios pendientes al cerrar ($result)"
      log_ok "$repo: commit de cambios pendientes"
    fi
    if git_has_origin "$dir"; then
      git_push_branch "$dir" "$(git_current_branch "$dir")" || die "$repo: no pude pushear"
      log_ok "$repo: $(git_current_branch "$dir") pusheada"
    fi
    pushed+=("$repo")
  done

  # --- 3. docs del ticket ---
  if [[ -n $docs ]]; then
    g "$docs" add -A -- "tickets/$ticket" 2>/dev/null || true
    if [[ -d $docs/ui-prototypes/$ticket ]]; then g "$docs" add -A -- "ui-prototypes/$ticket"; fi
    if ! g "$docs" diff --cached --quiet; then
      g "$docs" commit -q -m "docs($ticket): actualización ($result)"
      log_ok "docs: commit de tickets/$ticket"
    fi
    if git_has_origin "$docs"; then
      git_push_branch "$docs" "$branch" || die "no pude pushear docs ($branch)"
      log_ok "docs: $branch pusheada"
    fi
  else
    log_warn "no encontré los docs del ticket en su rama; no los pusheo"
  fi

  # --- 4. resultado para el worker ---
  if [[ -n ${RELAY_JOB_ID:-} ]]; then
    [[ $RELAY_JOB_ID =~ ^j[0-9TZ]+-[0-9a-f]{4}$ ]] || die "RELAY_JOB_ID inválido"
    local jd
    jd="$(relay_state_dir)/jobs/$RELAY_JOB_ID"
    mkdir -p "$jd"
    printf '%s\n' "$summary" >"$jd/summary"
    printf '%s\n' "${pushed[@]}" >"$jd/repos"
    printf '%s\n' "$result" >"$jd/status"
  fi
  relay_log "finish $ticket $result repos=${pushed[*]:-ninguno} ${summary:+— $summary}"
  log_ok "$ticket: $result — repos: ${pushed[*]:-ninguno}${summary:+ — $summary}"
}
