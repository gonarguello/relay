# shellcheck shell=bash
# relay switch-local [TICKET] ["nota"] — el ticket pasa del nodo remoto a esta máquina.

cmd_switch_local_usage() {
  cat <<'EOF'
Uso: relay switch-local [opciones] [TICKET] ["nota"]

Trae a esta máquina el ticket que trabaja un agente en el nodo remoto, sin perder nada:

  1. el agente remoto escribe el handover (skill relay-handover); su terminal se cierra
  2. el remoto pushea las ramas y lo no commiteado (origin/relay-wip/<T>) y baja su app
  3. acá: cada repo pasa a la rama del ticket con ese WIP aplicado sin commitear
  4. levanta la app (START_CMD) y abre un agente que sigue desde el handover

Si en el remoto no hay un agente trabajando el ticket, solo trae lo que haya en origin
(sirve también para terminar un switch-local que se cortó).

  TICKET        default: la rama actual de docs
  nota          para el agente remoto (queda en handover.md)
  --agent <a>   agente local (default: DEFAULT_AGENT)
  --no-agent    no abrir un agente al terminar
EOF
}

cmd_switch_local() {
  local agent='' no_agent=0 ticket='' note=''
  while (($#)); do
    case $1 in
      -h | --help) cmd_switch_local_usage; return 0 ;;
      --agent) agent=${2:-}; shift 2 || die "falta el valor de --agent" ;;
      --no-agent) no_agent=1; shift ;;
      -*) die "opción desconocida: $1" ;;
      *)
        if [[ -z $ticket ]] && ticket_valid "$1"; then ticket=$1
        elif [[ -z $note ]]; then note=$1
        else die "argumento inesperado: $1"
        fi
        shift
        ;;
    esac
  done
  ws_load
  [[ $(cfg NODE) == local ]] || die "switch-local se corre en la máquina local"
  if [[ -z $ticket ]]; then
    ticket=$(ticket_from_context) || die "no pude inferir el ticket: pasalo como argumento"
  fi
  ticket_valid "$ticket" || die "ticket inválido: $ticket"
  if ((!no_agent)); then agent=$(agent_resolve "$agent" DEFAULT_AGENT); fi

  # --- validación local (nada se modifica hasta acá) ---
  local branch dir
  local -a dirs=("$WS_DOCS")
  git_fetch_or_die "$WS_DOCS"
  branch=$(ticket_branch_in_repo "$WS_DOCS" "$ticket") || die "$ticket no tiene rama en $WS_DOCS_NAME"
  for dir in "${WS_REPOS[@]/#/$WS_ROOT/}"; do
    if git_is_repo "$dir"; then dirs+=("$dir"); fi
  done
  for dir in "${dirs[@]}"; do
    git_fetch_or_die "$dir"
    git_restore_check "$dir" "$branch" >/dev/null
  done
  if ((!no_agent)) && [[ -n $(hc_find_live "relay.ticket=$ticket") ]]; then
    die "ya hay un agente local de $ticket abierto; usá --no-agent o cerralo"
  fi
  remote_check

  # --- remoto: handover + checkpoint ---
  local r
  r=$(remote_worker switch-request --note "$note" "$ticket") || die "no pude pedir el cambio en $(remote_machine)"
  if [[ $r == none ]]; then
    log_info "no hay un agente remoto trabajando $ticket: traigo lo que está en origin"
  else
    switch_local_wait "$ticket"
  fi

  # --- local: ramas + WIP ---
  local res
  for dir in "${dirs[@]}"; do
    git_fetch_or_die "$dir"
    [[ $(git_restore_check "$dir" "$branch") != skip ]] || continue
    git_checkout_remote_branch "$dir" "$branch"
    res=$(git_wip_restore "$dir" "$branch" "$ticket")
    if [[ $res == restored ]]; then
      log_ok "$(basename "$dir"): en $branch con el trabajo sin commitear del remoto"
    else
      log_ok "$(basename "$dir"): en $branch"
    fi
  done
  relay_log "switch-local $ticket"

  local_app_start
  if ((no_agent)); then
    log_ok "$ticket está acá. Para abrir un agente: relay resume $ticket"
    return 0
  fi
  ticket_locate "$ticket"
  local addr
  addr=$(local_agent_launch "$agent" "viene del nodo remoto (relay switch-local). Lo que no estaba commiteado ya está aplicado en los repos, sin commitear.")
  log_ok "$ticket sigue acá con $agent (terminal $addr)"
}

# Espera a que el remoto termine el handover y el checkpoint. Tolera cortes de conexión.
switch_local_wait() {
  local t=$1 deadline st state msg last='' warned=0
  deadline=$(($(date +%s) + $(cfg_int SWITCH_TIMEOUT)))
  log_info "el agente remoto está escribiendo el handover; puede tardar unos minutos…"
  while :; do
    if ! st=$(remote_worker switch-status "$t" 2>/dev/null); then
      if ((!warned)); then log_warn "sin respuesta de $(remote_machine); sigo intentando"; warned=1; fi
    else
      state=$(jq -r .state <<<"$st")
      msg=$(jq -r .msg <<<"$st")
      if [[ $state != "$last" ]]; then
        case $state in
          handover | checkpoint) log_info "$(remote_machine): $msg" ;;
        esac
        last=$state
      fi
      case $state in
        done) log_ok "$(remote_machine): trabajo guardado en origin"; return 0 ;;
        failed) die "$(remote_machine) no pudo pasar el ticket: $msg (el trabajo sigue allá)" ;;
        none) die "el job remoto de $t terminó antes del cambio; corré de nuevo relay switch-local $t" ;;
      esac
    fi
    if (($(date +%s) >= deadline)); then
      die "el cambio sigue en curso en $(remote_machine); cuando termine, corré de nuevo: relay switch-local $t"
    fi
    sleep "${RELAY_SWITCH_POLL:-3}"
  done
}
