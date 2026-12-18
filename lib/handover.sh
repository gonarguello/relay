# shellcheck shell=bash
# handover.md: el contexto que viaja con un ticket entre máquinas (docs/design.md §10.7–§10.9).
# relay junta lo objetivo y escribe el frontmatter; el agente redacta el cuerpo con la skill
# relay-handover. Estado por ticket en <state>/handover/:
#   <T>.req   pedido de handover en curso {owner, note, at} (lo escribe relay antes de pedirlo)
#   <T>.done  epoch del último `relay pack-context --done`
# Requiere ws_load y ticket_locate.

if [[ -n ${_RELAY_HANDOVER_LOADED:-} ]]; then return 0; fi
_RELAY_HANDOVER_LOADED=1

handover_state_dir() { printf '%s/handover' "$(relay_state_dir)"; }
handover_file() { printf '%s/tickets/%s/handover.md' "$TK_DOCS" "$TK_TICKET"; }

handover_owner_valid() { [[ $1 == local || $1 == remote ]]; }

# handover_owner_of <archivo> → owner del frontmatter (vacío si no hay).
handover_owner_of() {
  [[ -f $1 ]] || return 0
  awk 'NR == 1 && $0 != "---" { exit } NR > 1 && $0 == "---" { exit }
       NR > 1 && /^owner:/ { sub(/^owner:[ \t]*/, ""); print; exit }' "$1"
}

# handover_set_request <owner> <nota> — registra el pedido que leerá `relay pack-context`.
handover_set_request() {
  mkdir -p "$(handover_state_dir)"
  jq -n --arg o "$1" --arg n "$2" --argjson at "$(date +%s)" '{owner: $o, note: $n, at: $at}' |
    write_atomic "$(handover_state_dir)/$TK_TICKET.req"
}

# handover_request_get <campo> → valor del pedido vigente (menos de 2 h), o nada.
handover_request_get() {
  local f
  f="$(handover_state_dir)/$TK_TICKET.req"
  [[ -f $f ]] || return 0
  jq -r --argjson now "$(date +%s)" --arg k "$1" 'select($now - .at < 7200) | .[$k] // empty' "$f" 2>/dev/null || true
}

# ¿Hubo un `relay pack-context --done` desde <epoch>?
handover_done_since() {
  local f at
  f="$(handover_state_dir)/$TK_TICKET.done"
  [[ -f $f ]] || return 1
  at=$(<"$f")
  [[ $at =~ ^[0-9]+$ ]] && ((at >= $1))
}

# handover_session_id → sesión del agente actual si relay la conoce.
handover_session_id() {
  if [[ -n ${RELAY_SESSION_ID:-} ]]; then printf '%s' "$RELAY_SESSION_ID"; return 0; fi
  if [[ ${RELAY_JOB_ID:-} =~ ^j[0-9TZ]+-[0-9a-f]{4}$ ]]; then
    cat "$(relay_state_dir)/jobs/$RELAY_JOB_ID/session_id" 2>/dev/null || true
  fi
}

# handover_frontmatter <archivo> <owner> — (re)escribe el frontmatter y conserva el cuerpo.
handover_frontmatter() {
  local f=$1 owner=$2 dir heads=() body
  for dir in "${TK_CODE_DIRS[@]}"; do
    if ticket_repo_touched "$dir"; then heads+=("$(basename "$dir")@$(g "$dir" rev-parse --short HEAD)"); fi
  done
  body=''
  if [[ -f $f ]]; then
    body=$(awk 'NR == 1 && $0 == "---" { fm = 1; next } fm && $0 == "---" { fm = 0; next } !fm { print }' "$f")
  fi
  {
    printf -- '---\nticket: %s\nowner: %s\nupdated_at: %s\nnode: %s\nbranch: %s\nsession_id: %s\nheads: %s\n---\n' \
      "$TK_TICKET" "$owner" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(cfg NODE)" "$TK_BRANCH" \
      "$(handover_session_id)" "$(join_by ' ' "${heads[@]}")"
    printf '%s\n' "$body"
  } | write_atomic "$f"
}

# handover_context <nota> — insumos objetivos para redactar el handover (stdout, markdown).
handover_context() {
  local note=$1
  printf '# Contexto de %s (%s, rama %s)\n\n' "$TK_TICKET" "$(cfg NODE)" "$TK_BRANCH"
  printf '## Nota del humano\n\n%s\n\n' "${note:-(sin nota)}"
  handover_repos_context
}

# handover_repos_context — estado de cada repo del ticket y preguntas (markdown).
handover_repos_context() {
  local dir base name jd
  base=$(cfg BASE_BRANCH)
  while IFS= read -r dir; do
    name=$(basename "$dir")
    printf '## %s\n\n```\n' "$name"
    printf '$ git status --short\n%s\n' "$(g "$dir" status --short 2>/dev/null | head -50)"
    if git_remote_branch_exists "$dir" "$base"; then
      printf '\n$ git log --oneline origin/%s..HEAD\n%s\n' "$base" \
        "$(g "$dir" log --oneline "origin/$base..HEAD" 2>/dev/null | head -20)"
      printf '\n$ git diff --stat origin/%s (incluye lo no commiteado)\n%s\n' "$base" \
        "$(g "$dir" diff --stat "origin/$base" 2>/dev/null | tail -25)"
    fi
    printf '```\n\n'
  done < <(ticket_dirs)
  printf '## Preguntas\n\n'
  [[ -f $TK_DOCS/tickets/$TK_TICKET/question.md ]] && printf -- '- hay question.md\n'
  [[ -f $TK_DOCS/tickets/$TK_TICKET/answer.md ]] && printf -- '- hay answer.md\n'
  if [[ ${RELAY_JOB_ID:-} =~ ^j[0-9TZ]+-[0-9a-f]{4}$ ]]; then
    jd="$(relay_state_dir)/jobs/$RELAY_JOB_ID"
    if [[ -f $jd/ask.json ]]; then printf -- '- pregunta sin responder: %s\n' "$(jq -r .question "$jd/ask.json")"; fi
  fi
  printf '\n'
}

# handover_ensure_file <nota> — crea handover.md desde la plantilla si no existe.
handover_ensure_file() {
  local f
  f=$(handover_file)
  [[ -f $f ]] && return 0
  mkdir -p "$(dirname "$f")"
  render_template "$(ws_template handover.md)" TICKET "$TK_TICKET" NOTE "${1:-(sin nota)}" >"$f"
}

# handover_check <archivo> — ¿el agente completó lo mínimo? (Immediate Next Steps con contenido)
handover_check() {
  local f=$1
  [[ -f $f ]] || die "no existe $f"
  awk '/^## +Immediate Next Steps/ { s = 1; next } /^## / { s = 0 }
       s && /<!--/ { c = 1 } s && c { if (/-->/) c = 0; next }
       s && NF { found = 1 } END { exit !found }' "$f" ||
    die "falta completar \"## Immediate Next Steps\" en $f"
  local n
  n=$(wc -l <"$f")
  if ((n > 200)); then log_warn "handover.md tiene $n líneas: apuntá a ~150"; fi
}

# handover_mark_done <owner> — frontmatter final + marca para quien espera el handover.
handover_mark_done() {
  local f
  f=$(handover_file)
  handover_check "$f"
  handover_frontmatter "$f" "$1"
  mkdir -p "$(handover_state_dir)"
  date +%s | write_atomic "$(handover_state_dir)/$TK_TICKET.done"
}

# handover_fallback <owner> <nota> <motivo> — handover sin el agente: lo objetivo y la nota.
handover_fallback() {
  local owner=$1 note=$2 reason=$3 f
  f=$(handover_file)
  mkdir -p "$(dirname "$f")"
  if [[ ! -f $f ]]; then
    render_template "$(ws_template handover.md)" TICKET "$TK_TICKET" NOTE "${note:-(sin nota)}" |
      sed 's/^<!-- pasos concretos.*-->$/- Revisar el estado de cada repo (abajo) y seguir con spec.md./' >"$f"
  fi
  {
    printf '\n## Actualización de relay (%s)\n\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf '> Escrita por relay sin el agente: %s.\n\n' "$reason"
    printf '**Nota del humano:** %s\n\n' "${note:-(sin nota)}"
    handover_repos_context | sed 's/^## /### /'
  } >>"$f"
  handover_frontmatter "$f" "$owner"
}

# handover_request <terminal> <owner> <nota> <timeout-s> — le pide el handover al agente de
# <terminal> y espera su `relay pack-context --done`. Devuelve ≠0 si no llegó a tiempo.
handover_request() {
  local t=$1 owner=$2 note=$3 to=$4 since state status prompt
  since=$(date +%s)
  handover_set_request "$owner" "$note"
  IFS=$HC_SEP read -r state status _ <<<"$(hc_status_tsv "$t")"
  [[ $state == live ]] || return 1
  if [[ $status == working ]]; then
    hc_wait "$t" "${RELAY_SWITCH_GRACE:-60}"
    IFS=$HC_SEP read -r state status _ <<<"$(hc_status_tsv "$t")"
    if [[ $status == working ]]; then
      log_info "el agente sigue trabajando: lo interrumpo para pedirle el handover"
      hc_interrupt "$t"
      sleep "${RELAY_SWITCH_SETTLE:-2}"
    fi
  fi
  if [[ $status == blocked ]]; then
    hc_keys "$t" esc || true
    sleep "${RELAY_SWITCH_SETTLE:-2}"
  fi
  prompt=$(render_template "$(ws_template prompts/handover.md)" TICKET "$TK_TICKET" \
    TARGET "$([[ $owner == local ]] && echo "la máquina local" || echo "el nodo remoto")" \
    TICKET_DIR "$TK_DIR" HANDOVER "$(handover_file)")
  hc_send "$t" "$prompt" || return 1
  while (($(date +%s) < since + to)); do
    if handover_done_since "$since"; then return 0; fi
    IFS=$HC_SEP read -r state _ <<<"$(hc_status_tsv "$t")"
    [[ $state == live ]] || return 1
    sleep "${RELAY_HANDOVER_POLL:-2}"
  done
  return 1
}

# close_agent_terminal <terminal> — espera que termine el turno (con tope) y la cierra.
close_agent_terminal() {
  local t=$1 i state status
  for ((i = 0; i < ${RELAY_CLOSE_GRACE_POLLS:-30}; i++)); do
    IFS=$HC_SEP read -r state status _ <<<"$(hc_status_tsv "$t")"
    [[ $state == live && $status == working ]] || break
    sleep 2
  done
  hc_kill_rm "$t"
}
