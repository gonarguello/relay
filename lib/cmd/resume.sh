# shellcheck shell=bash
# relay resume [--agent <a>] [--force] [TICKET] — abre un agente que retoma el ticket.

cmd_resume_usage() {
  cat <<'EOF'
Uso: relay resume [--agent <a>] [--force] [TICKET]

Abre un agente que retoma el ticket desde spec.md, handover.md y question/answer.md:

  local    en una tab nueva del space del workspace en herdr-app, parado en la raíz del
           workspace (los repos tienen que estar en la rama del ticket)
  remoto   encola un job resume con los datos del último job del ticket (retoma su sesión
           si el agente es el mismo)

  TICKET       default: la rama actual de docs
  --agent <a>  default: DEFAULT_AGENT (en remoto: el del último job)
  --force      aunque handover.md diga que el ticket está en la otra máquina
EOF
}

cmd_resume() {
  local agent='' force=0 ticket=''
  while (($#)); do
    case $1 in
      -h | --help) cmd_resume_usage; return 0 ;;
      --agent) agent=${2:-}; shift 2 || die "falta el valor de --agent" ;;
      --force) force=1; shift ;;
      -*) die "opción desconocida: $1" ;;
      *) [[ -z $ticket ]] || die "argumento inesperado: $1"; ticket=$1; shift ;;
    esac
  done
  config_load_machine
  if [[ $(cfg NODE) == remote ]]; then
    ticket_valid "$ticket" || die "en el nodo remoto pasá el ticket: relay resume <TICKET>"
    "$RELAY_HOME/bin/relay-worker" resume-ticket ${agent:+--agent "$agent"} "$ticket"
    return
  fi
  ws_load
  if [[ -z $ticket ]]; then
    ticket=$(ticket_from_context) || die "no pude inferir el ticket: pasalo como argumento"
  fi
  ticket_valid "$ticket" || die "ticket inválido: $ticket"
  agent=$(agent_resolve "$agent" DEFAULT_AGENT)
  ticket_locate "$ticket"
  [[ -n $TK_DOCS ]] ||
    die "$WS_DOCS_NAME no está en la rama de $ticket (si lo trabaja el remoto: relay switch-local $ticket)"
  local owner
  owner=$(handover_owner_of "$(handover_file)")
  if [[ -n $owner && $owner != local ]] && ((!force)); then
    die "handover.md dice que $ticket está en el nodo remoto (owner: $owner). Traelo con relay switch-local $ticket, o usá --force"
  fi
  local addr
  addr=$(local_agent_launch "$agent" "relay resume: seguí desde donde quedó.")
  log_ok "$ticket: $agent abierto en la terminal $addr"
}
