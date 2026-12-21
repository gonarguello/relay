# shellcheck shell=bash
# Preguntas al humano para los asistentes (instalador y relay setup). Leen de stdin (la
# terminal) y escriben en stderr. Con UI_AUTO=1 (--yes) no preguntan: devuelven el default.

if [[ -n ${_RELAY_UI_LOADED:-} ]]; then return 0; fi
_RELAY_UI_LOADED=1

UI_AUTO=${UI_AUTO:-0}
if [[ -t 2 && -z ${NO_COLOR:-} ]]; then
  _U_B=$'\e[1m' _U_D=$'\e[2m' _U_C=$'\e[36m' _U_0=$'\e[0m'
else
  _U_B='' _U_D='' _U_C='' _U_0=''
fi

# ui_interactive — ¿se puede preguntar? (stdin es una terminal y no hay --yes)
# (RELAY_UI_FORCE=1: los tests contestan por un pipe)
# (RELAY_NO_UI=1: nunca; lo usan los tests aunque corran desde una terminal)
ui_interactive() {
  ((!UI_AUTO)) || return 1
  [[ -z ${RELAY_UI_FORCE:-} ]] || return 0
  [[ -z ${RELAY_NO_UI:-} && -t 0 ]]
}

ui_title() { printf '\n%s%s%s\n' "$_U_B" "$*" "$_U_0" >&2; }
ui_note() { printf '  %s%s%s\n' "$_U_D" "$*" "$_U_0" >&2; }
ui_say() { printf '  %s\n' "$*" >&2; }

_ui_read() { # <prompt> → REPLY (EOF = vacío)
  printf '%s%s%s ' "$_U_C" "$1" "$_U_0" >&2
  IFS= read -r REPLY || REPLY=''
}

# ui_yesno <pregunta> <s|n> → 0 = sí
ui_yesno() {
  local q=$1 def=${2:-s} hint
  if [[ $def == s ]]; then hint='[S/n]'; else hint='[s/N]'; fi
  if ((UI_AUTO)); then [[ $def == s ]]; return; fi
  while :; do
    _ui_read "$q $hint"
    case ${REPLY,,} in
      '') [[ $def == s ]]; return ;;
      s | si | sí | y | yes) return 0 ;;
      n | no) return 1 ;;
      *) ui_note "respondé s o n" ;;
    esac
  done
}

# ui_input <pregunta> [default] [regex] → REPLY
ui_input() {
  local q=$1 def=${2:-} re=${3:-}
  if ((UI_AUTO)); then REPLY=$def; return 0; fi
  while :; do
    _ui_read "$q${def:+ [$def]}"
    [[ -n $REPLY ]] || REPLY=$def
    if [[ -z $re || $REPLY =~ $re ]]; then return 0; fi
    ui_note "valor inválido"
  done
}

# ui_secret <pregunta> → REPLY (sin eco)
ui_secret() {
  if ((UI_AUTO)); then REPLY=''; return 0; fi
  printf '%s%s%s ' "$_U_C" "$1" "$_U_0" >&2
  IFS= read -rs REPLY || REPLY=''
  printf '\n' >&2
}

# ui_choose <pregunta> <default 1..n> <opción…> → REPLY = número elegido
ui_choose() {
  local q=$1 def=$2 i
  shift 2
  if ((UI_AUTO)); then REPLY=$def; return 0; fi
  printf '%s%s%s\n' "$_U_B" "$q" "$_U_0" >&2
  for ((i = 1; i <= $#; i++)); do printf '  %d) %s\n' "$i" "${!i}" >&2; done
  while :; do
    _ui_read ">${def:+ [$def]}"
    [[ -n $REPLY ]] || REPLY=$def
    if [[ $REPLY =~ ^[0-9]+$ ]] && ((REPLY >= 1 && REPLY <= $#)); then return 0; fi
    ui_note "elegí un número del 1 al $#"
  done
}

# ui_wait <mensaje> — espera Enter
ui_wait() {
  ((UI_AUTO)) && return 0
  _ui_read "$1"
}
