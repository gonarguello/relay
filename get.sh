#!/bin/sh
# relay — instalación en una línea:
#
#   curl -fsSL https://raw.githubusercontent.com/gonarguello/relay/main/get.sh | bash
#
# Clona relay en RELAY_DIR (o lo actualiza si ya está) y corre install.sh: sin opciones, un
# asistente pregunta todo; con opciones (ver install.sh --help) o --yes, no pregunta nada.
# Corre con cualquier sh/bash; install.sh necesita bash >= 5.
#
#   RELAY_DIR   dónde vive el código (default: ~/.local/share/relay)
#   RELAY_REF   rama o tag a instalar (default: main)
#   RELAY_REPO  URL del repo (default: https://github.com/gonarguello/relay.git)
set -eu

REPO=${RELAY_REPO:-https://github.com/gonarguello/relay.git}
DIR=${RELAY_DIR:-$HOME/.local/share/relay}
REF=${RELAY_REF:-main}

say() { printf 'relay: %s\n' "$*" >&2; }
die() { say "$*"; exit 1; }

command -v git >/dev/null 2>&1 || die "falta git"

# bash >= 5: el del PATH o los de Homebrew (macOS trae 3.2 en /bin/bash)
BASH5=''
for b in bash /opt/homebrew/bin/bash /usr/local/bin/bash /home/linuxbrew/.linuxbrew/bin/bash; do
  p=$(command -v "$b" 2>/dev/null) || continue
  # shellcheck disable=SC2016 # lo expande el bash que se prueba
  if "$p" -c '[ "${BASH_VERSINFO[0]}" -ge 5 ]' 2>/dev/null; then BASH5=$p; break; fi
done
[ -n "$BASH5" ] || die "relay necesita bash >= 5 (macOS: brew install bash; Linux: el paquete bash)"

if [ -d "$DIR/.git" ]; then
  [ -z "$(git -C "$DIR" status --porcelain)" ] || die "$DIR tiene cambios locales; no lo actualizo"
  say "actualizando $DIR ($REF)"
  git -C "$DIR" fetch -q --tags --prune origin
  if git -C "$DIR" show-ref -q --verify "refs/remotes/origin/$REF"; then
    git -C "$DIR" checkout -q -B "$REF" "origin/$REF"
  else
    git -C "$DIR" checkout -q "$REF"   # tag o commit
  fi
else
  [ ! -e "$DIR" ] || die "$DIR existe y no es un clone de relay"
  say "clonando relay en $DIR ($REF)"
  mkdir -p "$(dirname "$DIR")"
  git clone -q --branch "$REF" "$REPO" "$DIR" 2>/dev/null || git clone -q "$REPO" "$DIR"
  git -C "$DIR" checkout -q "$REF"
fi

# Sin opciones: el asistente de install.sh pregunta por la terminal (stdin es el pipe de curl).
if [ $# -eq 0 ] && (exec </dev/tty) 2>/dev/null; then
  exec "$BASH5" "$DIR/install.sh" </dev/tty
fi
exec "$BASH5" "$DIR/install.sh" "$@" </dev/null
