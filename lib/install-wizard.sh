# shellcheck shell=bash
# shellcheck disable=SC2034 # node, with_*, do_linger y tg_test los lee install.sh
# Asistente del instalador: pregunta lo necesario y deja decididas las variables que usa
# install.sh (node, with_agents, with_poll, with_bot, do_linger, tg_test) y los valores de
# machine.conf a escribir (WIZ_CONF). Se usa sin flags y con una terminal, o con --yes.

declare -gA WIZ_CONF=()
GET_URL='https://raw.githubusercontent.com/gonarguello/relay/main/get.sh'
TG_API=${RELAY_TELEGRAM_API:-https://api.telegram.org}

_wiz_tg() { # <token> <método> [json] → respuesta cruda (el token va en un archivo de config de curl)
  local body=${3:-'{}'}
  "${RELAY_CURL_BIN:-curl}" -sS --max-time 15 -K <(printf 'url = "%s/bot%s/%s"\n' "$TG_API" "$1" "$2") \
    -H 'Content-Type: application/json' --data-binary "$body" 2>/dev/null
}
wiz_tg_me() { _wiz_tg "$1" getMe | jq -r 'select(.ok == true) | .result.username // empty' 2>/dev/null; }

# wiz_tg_sender <token> → "id<TAB>nombre" del último mensaje privado al bot (y lo marca leído)
wiz_tg_sender() {
  local res last
  res=$(_wiz_tg "$1" getUpdates '{"timeout":0,"allowed_updates":["message"]}') || return 1
  last=$(jq -r '[.result[]? | select(.message.chat.type == "private")] | last // empty
    | [(.message.chat.id | tostring),
       (.message.from | if .username then "@" + .username else ([.first_name, .last_name // empty] | join(" ")) end),
       (.update_id | tostring)] | @tsv' <<<"$res" 2>/dev/null)
  [[ -n $last ]] || return 1
  # confirma los updates leídos, así el bot no los procesa después
  _wiz_tg "$1" getUpdates "{\"offset\":$(($(cut -f3 <<<"$last") + 1)),\"timeout\":0}" >/dev/null || true
  cut -f1,2 <<<"$last"
}

_wiz_agent_label() { case $1 in claude) echo Claude ;; codex) echo Codex ;; *) echo "$1" ;; esac; }

_wiz_machine_specs() {
  local cores mem
  cores=$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo '?')
  mem=$(awk '/MemTotal/ {printf "%d", $2 / 1048576}' /proc/meminfo 2>/dev/null)
  [[ -n $mem ]] || mem=$(($(sysctl -n hw.memsize 2>/dev/null || echo 0) / 1073741824))
  printf '%s núcleos, %s GB' "$cores" "$mem"
}

# --- preguntas -------------------------------------------------------------------------

wiz_node() {
  local def=1
  if [[ -f $(machine_conf_path) ]]; then
    [[ $(cfg NODE) == remote ]] && def=2
  elif [[ $(uname -s) == Linux && -z ${DISPLAY:-}${WAYLAND_DISPLAY:-} ]] && has_cmd systemctl; then
    def=2
  fi
  ui_title "relay · instalación"
  ui_choose "¿Cómo vas a usar esta máquina?" "$def" \
    "Mi computadora: escribo specs, veo a los agentes trabajar y reviso" \
    "Un server: los agentes trabajan acá solos, aunque mi computadora esté apagada"
  if [[ $REPLY == 2 ]]; then node=remote; else node=local; fi
}

wiz_rest() {
  local root
  ui_title "Proyectos"
  ui_input "¿En qué carpeta están (o van a estar) tus proyectos?" "$(cfg WORKSPACES_ROOT)" '^[^"]+$'
  root=$REPLY
  WIZ_CONF[WORKSPACES_ROOT]=$root
  if [[ $node == local ]]; then wiz_remote_machine; fi
  wiz_agents "$root"
  if [[ $node == remote ]]; then
    wiz_poll
    wiz_telegram
    wiz_linger
  fi
}

wiz_remote_machine() {
  local -a names=() opts=()
  local def cur n st i
  cur=$(cfg REMOTE_MACHINE)
  ui_title "Server"
  if ! has_cmd "${RELAY_HC_BIN:-hc}"; then
    ui_note "Sin hc no hay server: los agentes trabajan solo acá. Instalá herdr-core y volvé a correr el instalador."
    return 0
  fi
  while IFS=$'\t' read -r n st; do
    [[ -n $n ]] || continue
    names+=("$n")
    opts+=("$n ($st)")
  done < <("${RELAY_HC_BIN:-hc}" machine ls --json 2>/dev/null | jq -r '.machines[]? | [.name, .state] | @tsv')
  opts+=("Ninguno por ahora: los agentes trabajan solo en esta máquina")
  def=${#opts[@]}
  for i in "${!names[@]}"; do
    if [[ ${names[i]} == "$cur" ]] || { [[ -z $cur ]] && ((${#names[@]} == 1)); }; then def=$((i + 1)); fi
  done
  if ((${#names[@]} == 0)); then
    ui_note "hc no conoce ninguna otra máquina. Para usar un server, agregalo a hc (hc machine --help) y volvé a correr el instalador."
    return 0
  fi
  ui_choose "¿En qué server trabajan los agentes? (máquinas que conoce hc)" "$def" "${opts[@]}"
  if ((REPLY > ${#names[@]})); then
    WIZ_CONF[REMOTE_MACHINE]=''
    return 0
  fi
  n=${names[REPLY - 1]}
  WIZ_CONF[REMOTE_MACHINE]=$n
  if "${RELAY_HC_BIN:-hc}" exec --on "$n" --timeout 15 -- relay-worker info >/dev/null 2>&1; then
    ui_note "✔ $n ya tiene relay"
  else
    WIZ_REMOTE_PENDING=$n
    ui_note "$n todavía no tiene relay: cuando termines acá, corré el mismo comando allá."
  fi
}

wiz_agents() {
  local root=$1 name a labels='' impl rev i
  local -a inst=()
  ui_title "Agentes"
  for name in $(agents_available); do
    agent_load "$name"
    if has_cmd "$AGENT_BIN"; then
      inst+=("$name")
      labels+="$(_wiz_agent_label "$name") ✔   "
    else
      labels+="$(_wiz_agent_label "$name") ✗   "
    fi
  done
  ui_say "En esta máquina: $labels"
  if ((${#inst[@]} == 0)); then
    ui_note "No encontré Claude Code ni Codex. Instalá al menos uno y volvé a correr el instalador."
    with_agents=0
    return 0
  fi
  local list
  list=$(for a in "${inst[@]}"; do _wiz_agent_label "$a"; done | paste -sd/ - | sed 's#/# y #g')
  if ui_yesno "¿Preparo a $list para relay? (skills de relay y confiar en $root)" s; then with_agents=1; else with_agents=0; fi

  if ((${#inst[@]} == 1)); then
    impl=${inst[0]} rev=${inst[0]}
    if [[ $node == remote ]]; then
      ui_note "Con un solo agente, el mismo revisa lo que implementa. Con otro instalado, los reviews son mejores."
    fi
  elif [[ $node == remote ]]; then
    local -a lbl=()
    for a in "${inst[@]}"; do lbl+=("$(_wiz_agent_label "$a")"); done
    i=1
    for a in "${!inst[@]}"; do [[ ${inst[a]} == "$(cfg DEFAULT_AGENT)" ]] && i=$((a + 1)); done
    ui_choose "¿Quién implementa y corrige?" "$i" "${lbl[@]}"
    impl=${inst[REPLY - 1]}
    i=1
    for a in "${!inst[@]}"; do [[ ${inst[a]} != "$impl" ]] && { i=$((a + 1)); break; }; done
    ui_choose "¿Quién revisa los PRs? (mejor otro agente que el que implementa)" "$i" "${lbl[@]}"
    rev=${inst[REPLY - 1]}
  else
    local -a lbl=()
    for a in "${inst[@]}"; do lbl+=("$(_wiz_agent_label "$a")"); done
    i=1
    for a in "${!inst[@]}"; do [[ ${inst[a]} == "$(cfg DEFAULT_AGENT)" ]] && i=$((a + 1)); done
    ui_choose "¿Con qué agente trabajás en esta máquina?" "$i" "${lbl[@]}"
    impl=${inst[REPLY - 1]} rev=$(cfg DEFAULT_REVIEWER_AGENT)
  fi
  WIZ_CONF[DEFAULT_AGENT]=$impl
  if [[ $node == remote ]]; then
    WIZ_CONF[DEFAULT_FIXER_AGENT]=$impl
    WIZ_CONF[DEFAULT_TRACKER_AGENT]=$impl
    WIZ_CONF[DEFAULT_REVIEWER_AGENT]=$rev
    ui_input "¿Cuántos agentes pueden trabajar a la vez? (esta máquina: $(_wiz_machine_specs))" "$(cfg MAX_WORKERS)" '^[1-9][0-9]?$'
    WIZ_CONF[MAX_WORKERS]=$REPLY
  fi
}

wiz_poll() {
  ui_title "Seguimiento automático"
  if ! has_cmd systemctl; then
    ui_note "Sin systemd no puedo dejar a relay revisando solo; se puede correr a mano: relay-worker poll"
    with_poll=0
    return 0
  fi
  if ui_yesno "¿Querés que relay siga solo los reviews de personas y los merges? (cada 5 min; también cierra jobs colgados y limpia el estado)" s; then
    with_poll=1
  else
    with_poll=0
  fi
}

wiz_telegram() {
  local tok chat me sender
  ui_title "Telegram"
  if ! has_cmd systemctl; then
    ui_note "Sin systemd no puedo dejar al bot corriendo; se configura después."
    return 0
  fi
  tok=$(cfg TELEGRAM_BOT_TOKEN) chat=$(cfg TELEGRAM_CHAT_ID)
  if [[ -n $tok && -n $chat ]]; then
    me=$(wiz_tg_me "$tok")
    if ui_yesno "Telegram ya está configurado (${me:+@$me}). ¿Lo dejo así?" s; then
      with_bot=1
      return 0
    fi
  elif ! ui_yesno "¿Querés avisos y respuestas por Telegram? (preguntas de los agentes, reviews trabados, merges)" s; then
    with_bot=0
    return 0
  fi
  if ((UI_AUTO)); then
    ui_note "Telegram se configura con preguntas: corré el instalador sin --yes."
    return 0
  fi
  ui_say "1. En Telegram, abrí @BotFather, mandale /newbot y seguí los pasos."
  ui_say "2. Copiá el token que te da al final (algo como 123456789:AAF…)."
  me=''
  for _ in 1 2 3; do
    ui_secret "Token:"
    tok=$REPLY
    if [[ ! $tok =~ ^[0-9]+:[A-Za-z0-9_-]+$ ]]; then
      ui_note "eso no parece un token"
      continue
    fi
    me=$(wiz_tg_me "$tok")
    [[ -n $me ]] && break
    ui_note "Telegram no aceptó ese token (o no hay conexión)"
  done
  if [[ -z $me ]]; then
    ui_note "Sigo sin Telegram; volvé a correr el instalador para configurarlo."
    return 0
  fi
  ui_note "✔ bot @$me"
  # si el bot ya corre, se queda con los mensajes: lo paro mientras detecto tu chat
  systemctl --user stop relay-bot >/dev/null 2>&1 || true
  ui_say "3. Abrí el chat con @$me en Telegram (https://t.me/$me), mandale cualquier mensaje y volvé."
  chat=''
  for _ in 1 2 3 4 5; do
    ui_wait "Apretá Enter cuando lo hayas mandado…"
    if sender=$(wiz_tg_sender "$tok"); then
      if ui_yesno "¿Sos ${sender#*$'\t'}?" s; then
        chat=${sender%%$'\t'*}
        break
      fi
      ui_note "Mandá otro mensaje desde tu cuenta."
    else
      ui_note "Todavía no llegó ningún mensaje."
    fi
  done
  if [[ -z $chat ]]; then
    ui_note "No pude identificar tu chat; volvé a correr el instalador para terminar con Telegram."
    return 0
  fi
  WIZ_CONF[TELEGRAM_BOT_TOKEN]=$tok
  WIZ_CONF[TELEGRAM_CHAT_ID]=$chat
  with_bot=1
  tg_test=1
}

wiz_linger() {
  ((with_poll || with_bot)) || return 0
  has_cmd loginctl || return 0
  [[ $(loginctl show-user "$USER" -p Linger --value 2>/dev/null) != yes ]] || return 0
  ui_title "Servicios"
  ui_say "Los servicios de relay se detienen cuando cerrás la sesión, salvo que actives «linger»."
  if ((UI_AUTO)); then
    ui_note "Para activarlo: sudo loginctl enable-linger $USER"
  elif ui_yesno "¿Lo activo? (te va a pedir la contraseña de sudo)" s; then
    do_linger=1
  fi
}

# --- cierre ------------------------------------------------------------------------------

wiz_apply_conf() { # <machine.conf>
  local k
  for k in "${!WIZ_CONF[@]}"; do config_file_set "$1" "$k" "${WIZ_CONF[$k]}"; done
}

wiz_next_steps() {
  ui_title "✔ relay está instalado"
  ui_say "Próximos pasos:"
  local n=1
  if [[ $node == local ]]; then
    if [[ -n ${WIZ_REMOTE_PENDING:-} ]]; then
      ui_say "$n. En $WIZ_REMOTE_PENDING, instalá relay con el mismo comando:"
      ui_note "curl -fsSL $GET_URL | bash"
      n=$((n + 1))
    fi
    if [[ -n ${WIZ_CONF[REMOTE_MACHINE]:-} ]]; then
      ui_say "$n. Verificá las dos máquinas: relay doctor --remote"
    else
      ui_say "$n. Verificá la instalación: relay doctor"
    fi
    n=$((n + 1))
    ui_say "$n. Configurá un proyecto: cd ${WIZ_CONF[WORKSPACES_ROOT]:-~/Documents/Workspace}/<proyecto> && relay setup"
  else
    ui_say "$n. En tu computadora, instalá relay con el mismo comando y elegí este server:"
    ui_note "curl -fsSL $GET_URL | bash"
    ui_say "$((n + 1)). Desde tu computadora: relay doctor --remote"
  fi
}
