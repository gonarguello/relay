# shellcheck shell=bash
# Adaptador: Claude Code. Contrato en docs/design.md §8.0.
# shellcheck disable=SC2034,SC2088,SC2016 # AGENT_* las lee lib/agents.sh; "~" se expande al usarse; filtros jq literales

AGENT_NAME=claude
AGENT_BIN=claude
AGENT_HC_APP=claude-code
AGENT_SESSION_MODE=preassign
AGENT_QUESTION_MODE=native
AGENT_SKILLS_DIR='~/.claude/skills'
AGENT_INSTRUCTIONS_ALIAS=CLAUDE.md

# argv NUL-separado para `hc run`.
agent_start_argv() {
  local sid=$1 prompt=$2 extra=()
  agent_extra_args extra
  printf '%s\0' claude --dangerously-skip-permissions --session-id "$sid" "${extra[@]}" "$prompt"
}

agent_resume_argv() {
  local sid=$1 prompt=$2 extra=()
  agent_extra_args extra
  printf '%s\0' claude --dangerously-skip-permissions --resume "$sid" "${extra[@]}" "$prompt"
}

# agent_startup_dialog <status-tsv> <pantalla> → teclas a enviar, o nada.
# Solo responde a diálogos conocidos (observados en F0); cualquier otro lo decide un humano.
agent_startup_dialog() {
  local tsv=$1 screen=$2 status kind msg
  IFS=${HC_SEP:-$'\x1f'} read -r _ status kind msg _ <<<"$tsv"
  if [[ $status == blocked && $kind == permission && $msg == *"trust this folder"* ]]; then
    echo "down enter"
  elif [[ $screen == *"Bypass Permissions mode"* && $screen == *"Yes, I accept"* ]]; then
    echo "down enter"
  elif [[ $screen == *"Try the new fullscreen renderer"* && $screen == *"Not now"* ]]; then
    echo "down enter"
  fi
}

# agent_session_exists <session_id> <cwd> — ¿hay transcript de esa sesión en este nodo?
agent_session_exists() {
  local dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects"
  [[ $1 =~ ^[0-9a-f-]{36}$ && -d $dir ]] || return 1
  [[ -n $(find "$dir" -maxdepth 2 -name "$1.jsonl" -print -quit 2>/dev/null) ]]
}

# agent_answer_native <terminal> <ask-json> <texto> — responde el diálogo de AskUserQuestion.
# Lee las opciones numeradas de la pantalla: las respuestas posibles van antes de "Type
# something" (después puede haber otras, p. ej. "Chat about this"). Si el texto coincide con
# una opción (o es su número) la elige; si no, va a "Type something" y lo escribe.
agent_answer_native() {
  local t=$1 text=$3 screen line n cur=1 target=0 typ=0 i want
  local re='^[[:space:]]*(❯[[:space:]]*)?([0-9]+)\.[[:space:]]+(.*[^[:space:]])[[:space:]]*$'
  local -a labels=()
  screen=$(hc_screen "$t")
  while IFS= read -r line; do
    [[ $line =~ $re ]] || continue
    n=${BASH_REMATCH[2]}
    if ((n == 1)); then labels=() cur=1 typ=0; fi   # me quedo con el último bloque numerado
    labels[n]=${BASH_REMATCH[3]}
    if [[ -n ${BASH_REMATCH[1]} ]]; then cur=$n; fi
    if ((typ == 0)) && [[ ${BASH_REMATCH[3]} == "Type something"* ]]; then typ=$n; fi
  done <<<"$screen"
  ((typ >= 2)) || return 1
  want=$(tr '[:upper:]' '[:lower:]' <<<"${text//[[:space:]]/}")
  for ((i = 1; i < typ; i++)); do
    if [[ $text == "$i" || $want == "$(tr '[:upper:]' '[:lower:]' <<<"${labels[i]//[[:space:]]/}")" ]]; then
      target=$i
      break
    fi
  done
  ((target)) || target=$typ
  local -a keys=()
  for ((i = cur; i < target; i++)); do keys+=(down); done
  for ((i = cur; i > target; i--)); do keys+=(up); done
  if ((target < typ)); then
    hc_keys "$t" "${keys[@]}" enter
  else
    if ((${#keys[@]})); then hc_keys "$t" "${keys[@]}"; fi
    sleep 1
    hc_send --force "$t" "$text"
  fi
}

# Preflight (install.sh --agents): confía WORKSPACES_ROOT y pre-acepta la advertencia de bypass.
agent_preflight() {
  local root=$1 cj="$HOME/.claude.json" settings="$HOME/.claude/settings.json"
  backup_once "$cj"
  json_set_file "$cj" '.projects[$p].hasTrustDialogAccepted = true' --arg p "$root"
  manifest_add "claude-trust $root"
  log_ok "claude: $root marcado como confiable"
  mkdir -p "$(dirname "$settings")"
  if [[ $(jq -r '.skipDangerousModePermissionPrompt // false' "$settings" 2>/dev/null) != true ]]; then
    backup_once "$settings"
    json_set_file "$settings" '.skipDangerousModePermissionPrompt = true'
    manifest_add "claude-skip-bypass-prompt"
    log_ok "claude: advertencia de bypass pre-aceptada"
  fi
}

agent_unpreflight() { # <línea del manifest>
  local line=$1 cj="$HOME/.claude.json" settings="$HOME/.claude/settings.json"
  case $line in
    "claude-trust "*)
      [[ -f $cj ]] && json_set_file "$cj" 'del(.projects[$p].hasTrustDialogAccepted)' --arg p "${line#claude-trust }"
      ;;
    claude-skip-bypass-prompt)
      [[ -f $settings ]] && json_set_file "$settings" 'del(.skipDangerousModePermissionPrompt)'
      ;;
  esac
  return 0
}
