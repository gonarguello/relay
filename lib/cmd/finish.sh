# shellcheck shell=bash
# relay finish ok|parked|failed ["resumen"] — lo llama el agente al terminar su tarea.

cmd_finish_usage() {
  cat <<'EOF'
Uso: relay finish ok|parked|failed ["resumen"]

Lo ejecuta el agente desde el worktree del ticket cuando termina:
  ok       valida (VALIDATION_LEVEL), commitea restos, pushea código y docs
  parked   commitea el WIP y pushea; el ticket queda esperando una respuesta
  failed   commitea lo que haya y pushea; el humano revisa

Si la validación falla con `ok`, sale con error y no cierra: corregí y volvé a correrlo.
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

  local top branch ticket
  top=$(git rev-parse --show-toplevel 2>/dev/null) || die "relay finish se corre dentro del repo del ticket"
  ws_load "$top"
  branch=$(git_current_branch "$top")
  ticket=${RELAY_TICKET:-${branch#*/}}
  ticket_valid "$ticket" || die "no pude determinar el ticket (rama: ${branch:-detached})"
  [[ $branch == */"$ticket" ]] || die "la rama actual ($branch) no es del ticket $ticket"

  # 1. validación
  if [[ $result == finished ]]; then
    local level var cmd
    level=$(cfg VALIDATION_LEVEL)
    var="VALIDATE_${level^^}"
    cmd=$(cfg "$var")
    if [[ -n $cmd ]]; then
      log_info "validando ($level): $cmd"
      if ! (cd "$top" && bash -c "$cmd"); then
        die "la validación falló; corregí y volvé a correr: relay finish ok"
      fi
      log_ok "validación ok"
    else
      log_warn "no hay $var en project.conf; no se valida"
    fi
  fi

  # 2. código: commit de restos + push
  if ! git_is_clean "$top"; then
    g "$top" add -A
    g "$top" commit -q -m "chore($ticket): cambios pendientes al cerrar ($result)"
    log_ok "commit de cambios pendientes"
  fi
  if git_has_origin "$top"; then
    g "$top" push -q -u origin "$branch" || die "no pude pushear $branch"
    log_ok "código: $branch pusheada"
  fi

  # 3. docs del ticket
  local docs=''
  if [[ -d $WS_ROOT/.worktrees/$WS_DOCS_NAME/$ticket ]]; then
    docs=$WS_ROOT/.worktrees/$WS_DOCS_NAME/$ticket
  elif [[ $(git_current_branch "$WS_DOCS") == "$branch" ]]; then
    docs=$WS_DOCS
  fi
  if [[ -n $docs ]]; then
    g "$docs" add -A -- "tickets/$ticket" 2>/dev/null || true
    if [[ -d $docs/ui-prototypes/$ticket ]]; then g "$docs" add -A -- "ui-prototypes/$ticket"; fi
    if ! g "$docs" diff --cached --quiet; then
      g "$docs" commit -q -m "docs($ticket): actualización ($result)"
      log_ok "docs: commit de tickets/$ticket"
    fi
    if git_has_origin "$docs"; then
      g "$docs" push -q -u origin "$branch" || die "no pude pushear docs ($branch)"
      log_ok "docs: $branch pusheada"
    fi
  else
    log_warn "no encontré los docs del ticket en la rama $branch; no los pusheo"
  fi

  # 4. resultado para el worker
  if [[ -n ${RELAY_JOB_ID:-} ]]; then
    [[ $RELAY_JOB_ID =~ ^j[0-9TZ]+-[0-9a-f]{4}$ ]] || die "RELAY_JOB_ID inválido"
    local jd
    jd="$(relay_state_dir)/jobs/$RELAY_JOB_ID"
    mkdir -p "$jd"
    printf '%s\n' "$summary" >"$jd/summary"
    printf '%s\n' "$result" >"$jd/status"
  fi
  relay_log "finish $ticket $result ${summary:+— $summary}"
  log_ok "$ticket: $result${summary:+ — $summary}"
}
