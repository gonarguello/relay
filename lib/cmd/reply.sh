# shellcheck shell=bash
# relay reply <TICKET> "<texto>" — responde la pregunta de un agente del nodo remoto.

cmd_reply_usage() {
  cat <<'EOF2'
Uso: relay reply <TICKET> "<texto>"

Responde la pregunta pendiente del agente que trabaja <TICKET> en el nodo remoto:

  en caliente   el agente sigue esperando: la respuesta se le entrega en su terminal
                (si la pregunta tiene opciones, podés responder con el texto o el número)
  en frío       el ticket quedó estacionado (nadie respondió a tiempo): se guarda en
                tickets/<TICKET>/answer.md y se encola un job que retoma la sesión del agente

En el nodo remoto corre directo; en la máquina local, vía hc (REMOTE_MACHINE).
EOF2
}

cmd_reply() {
  case ${1:-} in
    -h | --help) cmd_reply_usage; return 0 ;;
  esac
  (($# == 2)) || { cmd_reply_usage >&2; exit 2; }
  local ticket=$1 text=$2
  ticket_valid "$ticket" || die "ticket inválido '$ticket' (formato: ABC-123)"
  [[ -n $text ]] || die "falta el texto de la respuesta"
  config_load_machine
  if [[ $(cfg NODE) == remote ]]; then
    "$RELAY_HOME/bin/relay-worker" reply --via cli "$ticket" "$text"
  else
    remote_check
    remote_worker reply --via mac "$ticket" "$text" || die "no se pudo entregar la respuesta"
  fi
}
