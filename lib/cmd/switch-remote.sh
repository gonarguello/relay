# shellcheck shell=bash
# relay switch-remote [TICKET] ["nota"] — el ticket pasa de esta máquina al nodo remoto.

cmd_switch_remote_usage() {
  cat <<'EOF'
Uso: relay switch-remote [opciones] [TICKET] ["nota"]

Pasa el ticket que estás trabajando acá al nodo remoto (REMOTE_MACHINE), sin perder nada:

  1. le pide al agente local el handover (skill relay-handover → tickets/<T>/handover.md)
  2. cierra el agente local y baja la app (START_MODE / STOP_CMD)
  3. pushea las ramas del ticket y lo no commiteado a origin/relay-wip/<T> (copia en un stash)
  4. encola en el remoto un agente que restaura ese WIP y sigue desde el handover

  TICKET          default: la rama actual de docs
  nota            para quien sigue (queda en handover.md)
  --agent <a>     agente remoto (default: DEFAULT_AGENT)
  --terminal <t>  terminal del agente local, si relay no la encuentra sola
  --no-agent      no hay agente local: relay escribe el handover con lo objetivo y la nota
  --self          lo corre el agente de esta sesión, que ya escribió el handover
                  (relay pack-context --owner remote … --done): no busca ni cierra agentes
EOF
}

cmd_switch_remote() {
  local agent='' term_opt='' no_agent=0 self_opt=0 ticket='' note='' have_ticket=0
  while (($#)); do
    case $1 in
      -h | --help) cmd_switch_remote_usage; return 0 ;;
      --agent) agent=${2:-}; shift 2 || die "falta el valor de --agent" ;;
      --terminal) term_opt=${2:-}; shift 2 || die "falta el valor de --terminal" ;;
      --no-agent) no_agent=1; shift ;;
      --self) self_opt=1; shift ;;
      -*) die "opción desconocida: $1" ;;
      *)
        if ((!have_ticket)) && [[ -z $ticket ]] && ticket_valid "$1"; then ticket=$1 have_ticket=1
        elif [[ -z $note ]]; then note=$1
        else die "argumento inesperado: $1"
        fi
        shift
        ;;
    esac
  done
  ws_load
  [[ $(cfg NODE) == local ]] || die "switch-remote se corre en la máquina local"
  if [[ -z $ticket ]]; then
    ticket=$(ticket_from_context) || die "no pude inferir el ticket: pasalo como argumento"
  fi
  ticket_valid "$ticket" || die "ticket inválido: $ticket"
  agent=$(agent_resolve "$agent" DEFAULT_AGENT)
  ticket_locate "$ticket"
  [[ -n $TK_DOCS ]] || die "$WS_DOCS_NAME no está en la rama de $ticket: no hay nada local que pasar"
  git_has_origin "$TK_DOCS" || die "$WS_DOCS_NAME no tiene remote origin"

  # --- validación (nada se modifica hasta acá) ---
  remote_check
  local active
  active=$(remote_active "$ticket")
  [[ -z $active ]] || die "$ticket ya tiene un job en $(remote_machine) ($active)"
  ticket_checkpoint_check
  local term='' self=0
  if ((self_opt)); then
    self=1
    handover_done_since $(($(date +%s) - 3600)) ||
      die "--self: primero escribí el handover (relay pack-context --owner remote \"nota\", completalo y relay pack-context --owner remote --done)"
  elif ((!no_agent)); then term=$(local_agent_find "$ticket" "$term_opt"); fi
  if ((!self)) && [[ -n $term && $term == "${HC_TERMINAL_ID:-}" ]]; then
    # lo está corriendo el propio agente: no puede pedirse el handover a sí mismo
    self=1
    handover_done_since $(($(date +%s) - 3600)) ||
      die "estás dentro de la sesión del agente: primero escribí el handover (skill relay-handover) y volvé a correr relay switch-remote"
  fi

  # --- handover ---
  if ((self)); then
    log_ok "uso el handover que escribiste hace un rato"
  elif [[ -n $term ]]; then
    log_info "le pido el handover al agente ($term); puede tardar unos minutos…"
    if handover_request "$term" remote "$note" "$(cfg_int SWITCH_HANDOVER_TIMEOUT)"; then
      log_ok "handover escrito por el agente"
    else
      log_warn "el agente no completó el handover: lo escribo con lo objetivo y tu nota"
      handover_fallback remote "$note" "el agente local no completó el handover"
    fi
  else
    log_warn "no encontré un agente local de $ticket: escribo el handover con lo objetivo y tu nota"
    handover_fallback remote "$note" "no había un agente local"
  fi
  handover_frontmatter "$(handover_file)" remote

  # --- cierre local + checkpoint ---
  if [[ -n $term ]] && ((!self)); then
    close_agent_terminal "$term"
    log_ok "agente local cerrado ($term)"
  fi
  local_app_stop
  local out repo res
  out=$(ticket_checkpoint remote) || die "no pude guardar el trabajo; nada se movió al remoto (revisá los repos)"
  while IFS=$'\t' read -r repo res; do
    case $res in
      wip) log_ok "$repo: commits pusheados y cambios sin commitear en relay-wip/$ticket (copia local: git stash list)" ;;
      pushed) log_ok "$repo: commits pusheados" ;;
      *) log_ok "$repo: sin cambios pendientes" ;;
    esac
  done <<<"$out"

  # --- remoto ---
  ensure_remote_space "$WS_NAME"
  local id
  id=$(remote_worker enqueue resume "TICKET=$ticket" "WORKSPACE=$WS_NAME" "BRANCH=$TK_BRANCH" \
    "AGENT=$agent" "DOCS_URL=$(g "$TK_DOCS" remote get-url origin)" "REPO_URLS=$(ws_repo_urls)" \
    RESTORE=1 ORIGIN=cli) ||
    die "no pude encolar el job en $(remote_machine); el trabajo está en origin: reintentá relay switch-remote $ticket --no-agent"
  relay_log "switch-remote $ticket agent=$agent job=$id"
  log_ok "$ticket sigue en $(remote_machine) con $agent ($id)"
  if ((self)); then log_info "esta sesión ya no tiene que seguir con el ticket: cerrala"; fi
  log_info "lo ves en herdr-app → space relay-$WS_NAME"
  printf '%s\n' "$id"
}
