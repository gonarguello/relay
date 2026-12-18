# shellcheck shell=bash
# Agentes y app en la máquina local (Mac): ubicar el agente de un ticket, lanzarlo con el
# prompt resume y levantar/bajar la app del workspace. Requiere ws_load.

if [[ -n ${_RELAY_LOCAL_LOADED:-} ]]; then return 0; fi
_RELAY_LOCAL_LOADED=1

# Valores de status.app (hc) de los adaptadores instalados.
agents_hc_apps() {
  local f
  for f in "$RELAY_HOME"/agents/*.sh; do
    sed -n "s/^AGENT_HC_APP=['\"]\{0,1\}\([A-Za-z0-9_.-]*\).*/\1/p" "$f"
  done
}

# local_agent_find <ticket> [terminal] → dirección del agente local del ticket, o nada.
# Primero el que lanzó relay (label relay.ticket); si no, un agente cuyo directorio actual
# está dentro del workspace. Si hay más de uno, pide elegir con --terminal.
local_agent_find() {
  local t=$1 want=${2:-} a app cwd apps
  local -a found=()
  if [[ -n $want ]]; then
    hc_exists "$want" || die "no existe la terminal $want"
    printf '%s' "$want"
    return 0
  fi
  mapfile -t found < <(hc_find_live "relay.ticket=$t")
  if ((${#found[@]} > 1)); then die "hay varios agentes de $t (${found[*]}): elegí uno con --terminal"; fi
  if ((${#found[@]} == 1)); then printf '%s' "${found[0]}"; return 0; fi
  apps=" $(agents_hc_apps | paste -sd' ' -) "
  while IFS=$'\t' read -r a app; do
    [[ -n $a && $apps == *" $app "* ]] || continue
    cwd=$(hc_cwd "$a")
    cwd=$(cd "$cwd" 2>/dev/null && pwd -P) || continue
    [[ $cwd == "$WS_ROOT" || $cwd == "$WS_ROOT"/* ]] || continue
    [[ $cwd != "$WS_ROOT/.worktrees"* ]] || continue
    found+=("$a")
  done < <(hc_agents_live)
  if ((${#found[@]} > 1)); then
    die "hay varios agentes en $WS_NAME (${found[*]}): elegí el de $t con --terminal, o --no-agent"
  fi
  if ((${#found[@]} == 1)); then printf '%s' "${found[0]}"; fi
  return 0
}

app_term_name() { printf '%s' "app-$(tr '[:upper:]' '[:lower:]' <<<"$WS_NAME" | tr -c 'a-z0-9_\n-' '-' | cut -c1-28)"; }

# Baja la app del workspace: START_MODE=foreground → interrumpe la terminal app-<ws>;
# daemon → STOP_CMD.
local_app_stop() {
  local name cmd
  name=$(app_term_name)
  if [[ $(cfg START_MODE) == daemon ]]; then
    cmd=$(cfg STOP_CMD)
    [[ -n $cmd ]] || return 0
    log_info "bajando la app: $cmd"
    (cd "$WS_ROOT" && bash -c "$cmd") || log_warn "STOP_CMD falló; revisá la app a mano"
  elif hc_exists "$name"; then
    log_info "bajando la app ($name)"
    hc_interrupt "$name"
    hc_kill_rm "$name"
  fi
}

# Levanta la app del workspace con START_CMD (si está configurado).
local_app_start() {
  local name cmd space
  cmd=$(cfg START_CMD)
  [[ -n $cmd ]] || return 0
  name=$(app_term_name)
  if [[ $(cfg START_MODE) == daemon ]]; then
    log_info "levantando la app: $cmd"
    (cd "$WS_ROOT" && bash -c "$cmd") || log_warn "START_CMD falló; levantala a mano"
    return 0
  fi
  if [[ -n $(hc_find_live "relay.role=app" "relay.workspace=$WS_NAME") ]]; then return 0; fi
  local -a labels=(relay=1 relay.role=app "relay.workspace=$WS_NAME")
  space=$(local_space_id)
  if [[ -n $space ]]; then labels+=("herdr.space=$space"); fi
  hc_run_bg "$name" "$WS_ROOT" labels bash -c "$cmd" >/dev/null || { log_warn "no pude levantar la app"; return 0; }
  log_ok "app levantada en la terminal $name"
}

# local_space_id → id del space local de herdr-app para el workspace (lo crea si falta).
# Vacío si herdr-app no está abierto.
local_space_id() {
  local id
  app_available || return 0
  id=$("$HERDR_APP_BIN" ls 2>/dev/null |
    jq -r --arg f "$WS_ROOT" '.spaces[]? | select(.machine == null and .folder == $f) | .id' | head -1)
  if [[ -z $id ]]; then
    id=$("$HERDR_APP_BIN" "do" space.new --name "$WS_NAME" --folder "$WS_ROOT" --focus false 2>/dev/null |
      jq -r '.space // empty') || true
  fi
  space_bare_id "$id"
}

# local_agent_launch <agente> <motivo> — abre el agente del ticket ubicado (ticket_locate) en
# una tab nueva del space local, con el prompt resume. Imprime la dirección.
local_agent_launch() {
  local agent=$1 reason=$2 t=$TK_TICKET name sid='' prompt repos=() d space addr
  [[ -z $(hc_find_live "relay.ticket=$t") ]] || die "ya hay un agente de $t abierto ($(hc_find_live "relay.ticket=$t" | head -1))"
  agent_load "$agent"
  has_cmd "$AGENT_BIN" || die "$AGENT_BIN no está instalado en esta máquina"
  for d in "${TK_CODE_DIRS[@]}"; do repos+=("$(basename "$d")"); done
  if [[ $AGENT_SESSION_MODE == preassign ]]; then sid=$(new_session_id); fi
  prompt=$(render_template "$(ws_template prompts/resume.md)" \
    TICKET "$t" JOB_REF '' REASON "$reason" TICKET_DIR "$TK_DIR" \
    LAYOUT "$(ticket_layout "$(join_by ', ' "${repos[@]}")")" \
    TICKET_DOCS "$TK_DOCS/tickets/$t" EXTRA_DOCS "$(ticket_extra_docs)" \
    QUESTION_MODE "$AGENT_QUESTION_MODE" VALIDATION_LEVEL "$(cfg VALIDATION_LEVEL)")
  local -a argv=() labels=(relay=1 "relay.ticket=$t" relay.role=resume "relay.workspace=$WS_NAME")
  agent_argv start "$sid" "$prompt" argv
  space=$(local_space_id)
  if [[ -n $space ]]; then labels+=("herdr.space=$space"); fi
  name=$(tr '[:upper:]' '[:lower:]' <<<"$t")
  if hc_exists "$name"; then hc_kill_rm "$name"; fi # una terminal terminada con el mismo nombre
  addr=$(hc_run_bg "$name" "$TK_DIR" labels \
    env "RELAY_TICKET=$t" RELAY_NODE=local "RELAY_WORKSPACE=$WS_NAME" ${sid:+"RELAY_SESSION_ID=$sid"} \
    "${argv[@]}") || die "hc no pudo lanzar el agente"
  relay_log "resume local $t agent=$agent terminal=$addr"
  local_auto_trust "$addr"
  printf '%s' "$addr"
}

# Responde los diálogos de arranque conocidos del adaptador cargado (§8.4) durante unos segundos.
local_auto_trust() {
  local t=$1 i tsv status keys
  for ((i = 0; i < ${RELAY_LOCAL_TRUST_POLLS:-15}; i++)); do
    tsv=$(hc_status_tsv "$t")
    IFS=$HC_SEP read -r _ status _ <<<"$tsv"
    keys=$(agent_startup_dialog "$tsv" "$(hc_screen "$t")")
    if [[ -n $keys ]]; then
      # shellcheck disable=SC2086 # las teclas van como argumentos separados
      hc_keys "$t" $keys
    elif [[ $status == working ]]; then
      return 0
    fi
    sleep "${RELAY_LOCAL_TRUST_SLEEP:-1}"
  done
}
