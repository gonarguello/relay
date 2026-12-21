# shellcheck shell=bash
# relay gc — limpieza del estado runtime de esta máquina.

cmd_gc_usage() {
  cat <<'EOF'
Uso: relay gc [--dry-run]

Limpia el estado de relay en esta máquina (~/.local/state/relay):
  - rota logs/relay.log al pasar LOG_MAX_KB (conserva LOG_KEEP rotaciones)
  - borra jobs terminados hace más de RETENTION_DAYS días; siempre conserva el último de
    cada ticket y todos los de tickets con un job en curso o un review abierto
  - borra reviews cerrados (mergeado o tomado a mano), handovers y notificaciones viejas

No toca worktrees ni ramas: eso lo hace relay sync, que mira git y los PRs.
En el nodo remoto corre sola una vez por día (desde relay-poll.timer).

  --dry-run   muestra qué borraría, sin borrar
EOF
}

cmd_gc() {
  local dry=''
  while (($#)); do
    case $1 in
      -h | --help) cmd_gc_usage; return 0 ;;
      --dry-run) dry=--dry-run; shift ;;
      *) die "argumento inesperado: $1" ;;
    esac
  done
  config_load_machine
  local out
  out=$(gc_run ${dry:+"$dry"})
  if [[ -n $out ]]; then
    printf '%s\n' "$out"
  else
    log_ok "nada para limpiar (retención: $(cfg RETENTION_DAYS) días)"
  fi
  if [[ -z $dry ]]; then relay_log "gc manual: $(grep -c . <<<"$out" || true) cambio(s)"; fi
}
