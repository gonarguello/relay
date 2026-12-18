# shellcheck shell=bash
# relay pack-context [--owner local|remote] ["nota"] | --done — insumos para handover.md.

cmd_pack_context_usage() {
  cat <<'EOF'
Uso: relay pack-context [--owner local|remote] ["nota"]
     relay pack-context --done

Lo usa el agente con la skill relay-handover, desde el directorio del ticket (o la raíz
del workspace en local):

  (sin --done)  imprime el estado objetivo del ticket (repos, commits, diff, preguntas,
                nota del humano) y deja tickets/<T>/handover.md con sus secciones
  --done        verifica que handover.md esté completo, fija su frontmatter y avisa a relay
                que el handover terminó

  --owner       quién sigue con el ticket (default: el pedido de relay en curso, si no
                este nodo)
  nota          nota del humano (default: la del pedido de relay en curso)
EOF
}

cmd_pack_context() {
  local done=0 owner='' note='' have_note=0 ticket
  while (($#)); do
    case $1 in
      -h | --help) cmd_pack_context_usage; return 0 ;;
      --done) done=1; shift ;;
      --owner) owner=${2:-}; shift 2 || die "falta el valor de --owner" ;;
      -*) die "opción desconocida: $1" ;;
      *) note=$1 have_note=1; shift ;;
    esac
  done
  ws_load "$PWD"
  ticket=$(ticket_from_context) || die "no pude determinar el ticket: corré esto desde el directorio del ticket"
  ticket_valid "$ticket" || die "ticket inválido: $ticket"
  ticket_locate "$ticket"
  [[ -n $TK_DOCS ]] || die "$WS_DOCS_NAME no está en la rama de $ticket"

  [[ -n $owner ]] || owner=$(handover_request_get owner)
  [[ -n $owner ]] || owner=$(cfg NODE)
  handover_owner_valid "$owner" || die "--owner debe ser local o remote"
  ((have_note)) || note=$(handover_request_get note)

  if ((done)); then
    handover_mark_done "$owner"
    relay_log "pack-context --done $ticket owner=$owner"
    log_ok "handover de $ticket listo ($(handover_file)); terminá tu turno sin hacer nada más"
    return 0
  fi
  handover_ensure_file "$note"
  handover_frontmatter "$(handover_file)" "$owner"
  handover_context "$note"
  printf '## Siguiente paso\n\nCompletá %s (sin tocar el frontmatter) y ejecutá: relay pack-context --done\n' \
    "$(handover_file)"
}
