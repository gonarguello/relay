#!/usr/bin/env bash
# Instala relay en esta máquina: verifica dependencias, enlaza bin/ y crea config y estado.
# Es idempotente: se puede correr de nuevo después de un `git pull`.

if [ -z "${BASH_VERSINFO:-}" ] || [ "${BASH_VERSINFO[0]}" -lt 5 ]; then
  echo "relay: requiere bash >= 5 (actual: ${BASH_VERSION:-desconocido}). En macOS: brew install bash" >&2
  exit 1
fi
set -Eeuo pipefail

RELAY_HOME=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)
export RELAY_HOME
# shellcheck source=lib/common.sh
source "$RELAY_HOME/lib/common.sh"

usage() {
  cat <<'EOF'
Uso: ./install.sh [--node local|remote] [--bin-dir <dir>] [--check]

  --node      rol de esta máquina (default: local). Se escribe en machine.conf
              solo si el archivo no existe.
  --bin-dir   dónde enlazar los comandos (default: ~/.local/bin)
  --check     solo verifica dependencias; no modifica nada
EOF
}

node=local
bin_dir="$HOME/.local/bin"
check_only=0
while (($#)); do
  case $1 in
    -h | --help) usage; exit 0 ;;
    --node) [[ $# -ge 2 ]] || die "--node requiere un valor"; node=$2; shift 2 ;;
    --node=*) node=${1#*=}; shift ;;
    --bin-dir) [[ $# -ge 2 ]] || die "--bin-dir requiere un valor"; bin_dir=$2; shift 2 ;;
    --bin-dir=*) bin_dir=${1#*=}; shift ;;
    --check) check_only=1; shift ;;
    *) die "argumento inesperado: $1" ;;
  esac
done
[[ $node == local || $node == remote ]] || die "--node debe ser local o remote"

# --- dependencias ---------------------------------------------------------------
missing=0
check_dep() { # <cmd> <required|recommended> <para qué>
  if has_cmd "$1"; then
    log_ok "$1"
  elif [[ $2 == required ]]; then
    log_err "$1 — requerido ($3)"
    missing=1
  else
    log_warn "$1 — recomendado ($3)"
  fi
}

log_head "Dependencias ($node)"
log_ok "bash $BASH_VERSION"
check_dep git required "todo"
check_dep jq required "JSON de hc y gh"
check_dep gh recommended "PRs y review loop"
check_dep hc recommended "terminales y agentes (herdr-core)"
if [[ $node == remote ]]; then
  check_dep flock required "slots de la cola"
  check_dep curl required "bot de Telegram"
fi
if has_cmd git; then
  gv=$(git --version | awk '{print $3}')
  IFS=. read -r gmaj gmin _ <<<"$gv"
  if ((gmaj < 2 || (gmaj == 2 && gmin < 38))); then
    log_err "git $gv — se requiere >= 2.38"
    missing=1
  fi
fi
((missing == 0)) || die "faltan dependencias requeridas"
if ((check_only)); then exit 0; fi

# --- comandos -------------------------------------------------------------------
log_head "Comandos → $bin_dir"
mkdir -p "$bin_dir"
for src in "$RELAY_HOME"/bin/*; do
  [[ -f $src && -x $src ]] || continue
  dst="$bin_dir/$(basename "$src")"
  if [[ -e $dst && ! -L $dst ]]; then
    die "$dst existe y no es un symlink; no lo piso"
  fi
  ln -sfn "$src" "$dst"
  log_ok "$(basename "$src")"
done
case ":$PATH:" in
  *":$bin_dir:"*) ;;
  *) log_warn "$bin_dir no está en tu PATH; agregalo en tu perfil de shell" ;;
esac

# --- configuración de la máquina --------------------------------------------------
conf_dir=$(relay_config_dir)
conf="$conf_dir/machine.conf"
log_head "Configuración → $conf"
mkdir -p "$conf_dir"
if [[ -f $conf ]]; then
  log_ok "machine.conf ya existe (no se modifica)"
  if ! grep -Eq "^NODE=$node([[:space:]]|$)" "$conf"; then
    log_warn "machine.conf no dice NODE=$node; revisalo"
  fi
else
  (
    umask 077
    render_template "$RELAY_HOME/templates/machine.conf" NODE "$node" >"$conf"
  )
  log_ok "machine.conf creado (NODE=$node); revisalo"
fi
chmod 600 "$conf"

# --- estado -----------------------------------------------------------------------
state=$(relay_state_dir)
mkdir -p "$state"/{logs,locks,jobs,queue/pending,queue/running,queue/done}
log_ok "estado en $state"

log_ok "relay $RELAY_VERSION instalado"
