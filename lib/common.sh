# shellcheck shell=bash
# Utilidades comunes de relay: versión de bash, logging, errores y helpers chicos.
# Todo mensaje humano va a stderr; stdout queda para datos.

if [[ -n ${_RELAY_COMMON_LOADED:-} ]]; then return 0; fi
_RELAY_COMMON_LOADED=1

if [ -z "${BASH_VERSINFO:-}" ] || [ "${BASH_VERSINFO[0]}" -lt 5 ]; then
  echo "relay: requiere bash >= 5 (actual: ${BASH_VERSION:-desconocido}). En macOS: brew install bash" >&2
  exit 1
fi

shopt -s extglob
# En bash >= 5.2, '&' en el reemplazo de ${var//pat/rep} inserta el match.
# Lo desactivamos: los valores (URLs, etc.) se insertan literales.
shopt -u patsub_replacement 2>/dev/null || true

# shellcheck disable=SC2034 # se usa en bin/relay e install.sh
RELAY_VERSION=0.1.0

if [[ -t 2 && -z ${NO_COLOR:-} ]]; then
  _C_RED=$'\e[31m' _C_GREEN=$'\e[32m' _C_YELLOW=$'\e[33m' _C_BLUE=$'\e[34m'
  _C_BOLD=$'\e[1m' _C_RESET=$'\e[0m'
else
  _C_RED='' _C_GREEN='' _C_YELLOW='' _C_BLUE='' _C_BOLD='' _C_RESET=''
fi

log_info() { printf '%s→%s %s\n' "$_C_BLUE" "$_C_RESET" "$*" >&2; }
log_ok()   { printf '%s✔%s %s\n' "$_C_GREEN" "$_C_RESET" "$*" >&2; }
log_warn() { printf '%s⚠%s %s\n' "$_C_YELLOW" "$_C_RESET" "$*" >&2; }
log_err()  { printf '%s✖%s %s\n' "$_C_RED" "$_C_RESET" "$*" >&2; }
log_head() { printf '%s%s%s\n' "$_C_BOLD" "$*" "$_C_RESET" >&2; }

die() {
  log_err "$*"
  exit 1
}

has_cmd() { command -v "$1" >/dev/null 2>&1; }

require_cmd() {
  local c
  for c in "$@"; do
    has_cmd "$c" || die "falta el comando '$c'"
  done
}

# Expande un '~' inicial a $HOME. No evalúa nada más.
# shellcheck disable=SC2088 # comparamos el literal "~", no queremos expandirlo
expand_tilde() {
  local p=$1
  if [[ $p == "~" ]]; then
    p=$HOME
  elif [[ $p == "~/"* ]]; then
    p=$HOME/${p:2}
  fi
  printf '%s' "$p"
}

relay_config_dir() { printf '%s' "${RELAY_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/relay}"; }
relay_state_dir()  { printf '%s' "${RELAY_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/relay}"; }

# Registro persistente (best effort: nunca hace fallar al comando).
relay_log() {
  local dir
  dir="$(relay_state_dir)/logs"
  mkdir -p "$dir" 2>/dev/null || return 0
  printf '%s [%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${RELAY_CMD:-relay}" "$*" \
    >>"$dir/relay.log" 2>/dev/null || true
}

# Clave de ticket estilo Jira/Linear: ABC-123.
ticket_valid() { [[ $1 =~ ^[A-Z][A-Z0-9]+-[0-9]+$ ]]; }

# Permisos octales de un archivo (GNU primero; en BSD `stat -f` significa otra cosa en Linux).
file_mode() {
  stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}

# render_template <archivo> [CLAVE VALOR]... → reemplaza {{CLAVE}} por VALOR, literal.
render_template() {
  local content key val
  content=$(<"$1")
  shift
  while (($# >= 2)); do
    key=$1 val=$2
    shift 2
    content=${content//"{{$key}}"/$val}
  done
  printf '%s\n' "$content"
}

# Escritura atómica (tmp + mv en el mismo directorio).
write_atomic() { # <archivo> ← stdin
  local f=$1 tmp
  tmp="$(dirname "$f")/.tmp-$$-$RANDOM"
  cat >"$tmp"
  mv "$tmp" "$f"
}

# join_by <sep> <items...>
join_by() {
  local sep=$1 out='' item
  shift
  for item in "$@"; do
    if [[ -z $out ]]; then out=$item; else out+=$sep$item; fi
  done
  printf '%s' "$out"
}

# print_table: lee TSV de stdin (primera línea = encabezado) y lo imprime alineado en stdout.
# Las celdas no pueden estar vacías (read colapsa tabs consecutivos): usar '-'.
print_table() {
  local -a lines widths=() cells
  local line i n
  mapfile -t lines
  ((${#lines[@]})) || return 0
  for line in "${lines[@]}"; do
    IFS=$'\t' read -ra cells <<<"$line"
    for i in "${!cells[@]}"; do
      n=${#cells[i]}
      if ((n > ${widths[i]:-0})); then widths[i]=$n; fi
    done
  done
  local first=1 out
  for line in "${lines[@]}"; do
    IFS=$'\t' read -ra cells <<<"$line"
    out=''
    for i in "${!cells[@]}"; do
      if ((i == ${#cells[@]} - 1)); then
        out+=${cells[i]}
      else
        # relleno por caracteres (printf %-*s cuenta bytes y desalinea UTF-8)
        out+=${cells[i]}$(printf '%*s' $((widths[i] - ${#cells[i]} + 2)) '')
      fi
    done
    if ((first)); then
      printf '%s%s%s\n' "$_C_BOLD" "$out" "$_C_RESET"
      first=0
    else
      printf '%s\n' "$out"
    fi
  done
}
