# shellcheck shell=bash
# relay view — asegura el space relay-<workspace> en herdr-app y muestra ahí los jobs remotos.

cmd_view_usage() {
  cat <<'EOF'
Uso: relay view

Crea (si falta) el space relay-<workspace> en herdr-app para el nodo remoto y le pone
ese space a los agentes remotos del workspace que estén corriendo ocultos (por ejemplo,
los lanzados desde Telegram con la ventana cerrada).
EOF
}

cmd_view() {
  case ${1:-} in
    -h | --help) cmd_view_usage; return 0 ;;
    '') ;;
    *) die "argumento inesperado: $1" ;;
  esac
  ws_load
  remote_check
  app_available || die "herdr-app no está abierto"
  ensure_remote_space "$WS_NAME"
  log_ok "abrí herdr-app → space relay-$WS_NAME"
}
