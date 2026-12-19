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

En el review loop (RELAY_ROLE, lo pone relay):
  review     no valida ni publica código (el árbol tiene que quedar limpio); exige
             review/review-<R>.md con el formato de adversarial-review y pushea docs
  fix        además de lo de `ok`, exige review/fix-<R>.md respondiendo cada hallazgo
  followup   no toca código; pushea docs (specs nuevas y followups.md)
EOF
}

cmd_finish() {
  local result=${1:-} summary=${2:-}
  case $result in
    -h | --help) cmd_finish_usage; return 0 ;;
    ok) result=finished ;;
    parked | failed) ;;
    *) cmd_finish_usage >&2; exit 2 ;;
  esac

  local ticket repo dir docs branch
  ws_load "$PWD"
  ticket=$(ticket_from_context) || die "no pude determinar el ticket: corré relay finish desde el directorio del ticket"
  ticket_valid "$ticket" || die "ticket inválido: $ticket"

  # --- dónde están los repos del ticket: directorio del ticket (remoto) o el workspace ---
  ticket_locate "$ticket"
  docs=$TK_DOCS branch=$TK_BRANCH
  local -a code_dirs=("${TK_CODE_DIRS[@]}")

  local role=${RELAY_ROLE:-implement} round=${RELAY_ROUND:-}
  case $role in
    implement | resume) ;;
    review | fix | followup)
      [[ -n $docs ]] || die "no encontré los docs del ticket en su rama"
      if [[ $role != followup ]]; then [[ $round =~ ^[0-9]+$ ]] || die "RELAY_ROUND inválido o faltante"; fi
      ;;
    *) die "RELAY_ROLE desconocido: $role" ;;
  esac

  local -a touched=()
  for dir in "${code_dirs[@]}"; do
    [[ $(git_current_branch "$dir") == */"$ticket" ]] || die "$(basename "$dir") no está en la rama del ticket"
    if [[ $role == review || $role == followup ]]; then
      # el reviewer y los tickets de seguimiento no cambian código
      git_is_clean "$dir" ||
        die "$(basename "$dir") tiene cambios sin commitear: en un $role no se modifica código (descartalos y volvé a correr relay finish)"
      continue
    fi
    if ticket_repo_touched "$dir"; then touched+=("$dir"); fi
  done
  if ((${#touched[@]} == 0)) && [[ $role != review && $role != followup ]]; then
    log_warn "ningún repo de código tiene cambios para $ticket"
  fi
  if [[ $result == finished ]]; then
    case $role in
      review) review_check "$(review_file "$docs" "$ticket" "$round")" "$round" ;;
      fix) fix_check "$(fix_file "$docs" "$ticket" "$round")" "$(review_file "$docs" "$ticket" "$round")" "$round" ;;
    esac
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
    # followup: las specs de los tickets de seguimiento nuevos (no toca specs existentes)
    if [[ $role == followup ]]; then
      g "$docs" ls-files --others --exclude-standard -- tickets | while IFS= read -r f; do g "$docs" add -- "$f"; done
    fi
    if [[ -d $docs/ui-prototypes/$ticket ]]; then g "$docs" add -A -- "ui-prototypes/$ticket"; fi
    if ! g "$docs" diff --cached --quiet; then
      local msg="docs($ticket): actualización ($result)"
      case $role in
        review) msg="docs($ticket): review ronda $round ($(review_verdict "$(review_file "$docs" "$ticket" "$round")" 2>/dev/null || echo "$result"))" ;;
        fix) msg="docs($ticket): respuesta al review de la ronda $round" ;;
        followup) msg="docs($ticket): tickets de seguimiento" ;;
      esac
      g "$docs" commit -q -m "$msg"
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
