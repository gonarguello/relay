# shellcheck shell=bash
# Único punto de contacto con herdr-core (hc) y herdr-app. Ver docs/design.md §8.
# herdr-core es 0.1.x: si su CLI cambia, se ajusta acá y en ningún otro lado.

if [[ -n ${_RELAY_HC_LOADED:-} ]]; then return 0; fi
_RELAY_HC_LOADED=1

HC_BIN=${RELAY_HC_BIN:-hc}
HERDR_APP_BIN=${RELAY_HERDR_APP_BIN:-herdr-app}

_hc() { "$HC_BIN" "$@"; }

# --- terminales -------------------------------------------------------------------

# hc_run_bg <nombre> <cwd> <array-de-labels> <argv...> → dirección (t7 o máquina/t7)
hc_run_bg() {
  local name=$1 cwd=$2 l out
  local -n _hc_labels=$3
  shift 3
  local args=(run --bg --no-parent --json --name "$name" --cwd "$cwd")
  for l in "${_hc_labels[@]}"; do args+=(--label "$l"); done
  out=$(_hc "${args[@]}" -- "$@") || return 1
  jq -er '.address' <<<"$out"
}

hc_get() { _hc get --json "$1" 2>/dev/null; }
hc_exists() { hc_get "$1" >/dev/null; }

# Separador de campos del estado: \x1f (no es espacio, así `read` no junta campos vacíos
# consecutivos como pasa con TAB). Leer con: IFS=$HC_SEP read -r state status kind msg turn
HC_SEP=$'\x1f'

# hc_status_tsv <t> → "estado␟status␟kind␟msg␟turn"
#   estado: live|finished|gone   status: working|idle|done|blocked|error|none
hc_status_tsv() {
  local json
  json=$(hc_get "$1") || { printf 'gone%snone%s%s%s0\n' "$HC_SEP" "$HC_SEP" "$HC_SEP" "$HC_SEP"; return 0; }
  jq -r '[(.state // "unknown"), (.status.state // "none"), (.status.kind // ""),
          ((.status.msg // "") | gsub("[\t\n\u001f]"; " ")), ((.turn // 0) | tostring)] | join("\u001f")' <<<"$json"
}

hc_screen() { _hc read "$1" --lines 0 2>/dev/null || true; }
hc_tail() { _hc read "$1" --lines "${2:-30}" 2>/dev/null || true; }
hc_keys() {
  local t=$1
  shift
  _hc keys "$t" "$@" >/dev/null
}
hc_send() { _hc send "$@" >/dev/null; }
# Aprieta la tecla de stop del programa (hc sabe cuál es para cada agente).
hc_interrupt() { _hc interrupt "$1" >/dev/null 2>&1 || true; }
# Espera a que deje de trabajar (o el timeout). Nunca falla: el llamador re-evalúa.
hc_wait() { _hc wait "$1" --timeout "${2:-60}" >/dev/null 2>&1 || true; }
hc_kill_rm() {
  _hc kill "$1" >/dev/null 2>&1 || true
  _hc rm "$1" >/dev/null 2>&1 || true
}
hc_label() {
  local t=$1
  shift
  _hc label "$t" "$@" >/dev/null
}

# hc_find_live <label k=v>… → direcciones de terminales vivas con esos labels.
# (`hc ls` no devuelve los labels: el filtro lo hace hc)
hc_find_live() {
  local args=(ls --json) l
  for l in "$@"; do args+=(--label "$l"); done
  _hc "${args[@]}" 2>/dev/null | jq -r '.terminals[]? | select(.state == "live") | .address'
}

# hc_agents_live → "dirección<TAB>app" de las terminales vivas con un agente reconocido por hc.
hc_agents_live() {
  _hc ls --json 2>/dev/null | jq -r '.terminals[]? | select(.state == "live" and (.agent // "") != "")
    | "\(.address)\t\(.agent)"'
}

# hc_cwd <t> → directorio actual del programa en primer plano (o el de la terminal).
hc_cwd() { hc_get "$1" | jq -r '.foreground.cwd // .cwd // empty'; }

# --- otra máquina -----------------------------------------------------------------

# hc_remote_exec <máquina> <timeout-s> <argv...> → stdout del comando; devuelve su código.
hc_remote_exec() {
  local m=$1 to=$2
  shift 2
  _hc exec --on "$m" --timeout "$to" -- "$@"
}

# --- herdr-app (ventana; solo en la máquina local) ---------------------------------

app_available() { has_cmd "$HERDR_APP_BIN" && "$HERDR_APP_BIN" status >/dev/null 2>&1; }

# app_find_space <nombre> <máquina> → id completo (p. ej. iris/spd…) o nada.
app_find_space() {
  "$HERDR_APP_BIN" ls 2>/dev/null |
    jq -r --arg n "$1" --arg m "$2" '.spaces[]? | select(.name == $n and .machine == $m) | .id' |
    head -1
}

# app_new_space <nombre> <máquina> <carpeta> → id completo del space creado.
app_new_space() {
  "$HERDR_APP_BIN" "do" space.new --name "$1" --machine "$2" --folder "$3" --focus false 2>/dev/null |
    jq -er '.space'
}

# El label herdr.space usa el id sin el prefijo de máquina.
space_bare_id() { printf '%s' "${1##*/}"; }
