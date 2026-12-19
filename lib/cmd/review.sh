# shellcheck shell=bash
# relay review <TICKET> continue|merge|takeover|status — decide un review en need-input.

cmd_review_usage() {
  cat <<'EOF2'
Uso: relay review <TICKET> continue|merge|takeover|status

Decide qué hace el review loop cuando frenó (label relay:need-input, §13.4):

  continue   otra ronda: un fix y un review más (o reintenta el paso que falló)
  merge      mergea igual; los hallazgos pendientes pasan a tickets de seguimiento
  takeover   relay deja de seguir los PRs (label relay:manual): lo seguís vos
  status     estado del review en el nodo remoto (JSON)

También desde los botones del aviso de Telegram o con /review en el bot.
EOF2
}

cmd_review() {
  case ${1:-} in
    -h | --help) cmd_review_usage; return 0 ;;
  esac
  (($# == 2)) || { cmd_review_usage >&2; exit 2; }
  ticket_valid "$1" || die "ticket inválido: $1"
  case $2 in continue | merge | takeover | status) ;; *) die "acción inválida: $2" ;; esac
  config_load_machine
  if [[ $(cfg NODE) == remote ]]; then
    "$RELAY_HOME/bin/relay-worker" review "$1" "$2"
    return
  fi
  RELAY_REMOTE_TIMEOUT=${RELAY_REMOTE_TIMEOUT:-180} remote_worker review --via cli "$1" "$2"
}
