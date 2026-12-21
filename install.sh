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
# shellcheck source=lib/config.sh
source "$RELAY_HOME/lib/config.sh"
# shellcheck source=lib/agents.sh
source "$RELAY_HOME/lib/agents.sh"
# shellcheck source=lib/ui.sh
source "$RELAY_HOME/lib/ui.sh"
# shellcheck source=lib/install-wizard.sh
source "$RELAY_HOME/lib/install-wizard.sh"

usage() {
  cat <<'EOF'
Uso: ./install.sh                 (con una terminal: pregunta todo; lo recomendado)
       ./install.sh --yes           (sin preguntar: acepta lo detectado y los defaults)
       ./install.sh [--node local|remote] [--bin-dir <dir>] [--agents] [--bot] [--poll] [--check]
       ./install.sh --uninstall [--bin-dir <dir>]

Con opciones de modo (--node, --agents, --bot, --poll, --check) no pregunta nada.

  --node       rol de esta máquina (default: local). Se escribe en machine.conf
               solo si el archivo no existe.
  --bin-dir    dónde enlazar los comandos (default: ~/.local/bin)
  --agents     además configura los agentes instalados (Claude, Codex): enlaza las
               skills de relay y marca WORKSPACES_ROOT como carpeta de confianza.
               Hace backup (<archivo>.relay-bak.<fecha>) antes de editar.
  --bot        (solo remoto, Linux) instala y arranca el servicio systemd --user
               relay-bot. Requiere TELEGRAM_BOT_TOKEN y TELEGRAM_CHAT_ID en machine.conf
  --poll       (solo remoto, Linux) instala y arranca relay-poll.timer: cada POLL_INTERVAL
               revisa los PRs en review de una persona (modo other) y los auto-merge
  --check      solo verifica dependencias; no modifica nada
  (las opciones de la última instalación quedan guardadas: relay update las repite)
  --uninstall  revierte lo que agregó relay (symlinks, skills, confianza). Conserva
               machine.conf, el estado y los backups.
EOF
}

node=local
bin_dir="$HOME/.local/bin"
check_only=0
with_agents=0
with_bot=0
with_poll=0
uninstall=0
mode_flags=0 bin_given=0 do_linger=0 tg_test=0
while (($#)); do
  case $1 in
    -h | --help) usage; exit 0 ;;
    --node) [[ $# -ge 2 ]] || die "--node requiere un valor"; node=$2; mode_flags=1; shift 2 ;;
    --node=*) node=${1#*=}; mode_flags=1; shift ;;
    --bin-dir) [[ $# -ge 2 ]] || die "--bin-dir requiere un valor"; bin_dir=$2; bin_given=1; shift 2 ;;
    --bin-dir=*) bin_dir=${1#*=}; bin_given=1; shift ;;
    --check) check_only=1; mode_flags=1; shift ;;
    --agents) with_agents=1; mode_flags=1; shift ;;
    --bot) with_bot=1; mode_flags=1; shift ;;
    --poll) with_poll=1; mode_flags=1; shift ;;
    --uninstall) uninstall=1; mode_flags=1; shift ;;
    -y | --yes) UI_AUTO=1; shift ;;
    *) die "argumento inesperado: $1" ;;
  esac
done
[[ $node == local || $node == remote ]] || die "--node debe ser local o remote"
if ((with_bot)) && [[ $node != remote ]]; then die "--bot es solo para el nodo remoto (--node remote)"; fi
if ((with_poll)) && [[ $node != remote ]]; then die "--poll es solo para el nodo remoto (--node remote)"; fi
unit_dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"

# Asistente: sin opciones de modo, con una terminal (o con --yes)
wizard=0
if ((!mode_flags)) && { ((UI_AUTO)) || ui_interactive; }; then
  wizard=1
  config_load_machine
  wiz_node
fi

# --- desinstalación ---------------------------------------------------------------
if ((uninstall)); then
  log_head "Desinstalando relay"
  for dst in "$bin_dir"/*; do
    if [[ -L $dst && $(readlink "$dst") == "$RELAY_HOME"/bin/* ]]; then
      rm "$dst"
      log_ok "quitado $dst"
    fi
  done
  manifest="$(relay_state_dir)/install-manifest"
  if [[ -f $manifest ]]; then
    config_load_machine
    while IFS= read -r line; do
      case $line in
        "symlink "*)
          p=${line#symlink }
          if [[ -L $p && $(readlink "$p") == "$RELAY_HOME"/* ]]; then rm "$p" && log_ok "quitado $p"; fi
          ;;
        claude-*) agent_load claude && agent_unpreflight "$line" && log_ok "revertido: $line" ;;
        codex-*) agent_load codex && agent_unpreflight "$line" && log_ok "revertido: $line" ;;
        "systemd relay-bot")
          systemctl --user disable --now relay-bot.service >/dev/null 2>&1 || true
          rm -f "$unit_dir/relay-bot.service"
          systemctl --user daemon-reload >/dev/null 2>&1 || true
          log_ok "servicio relay-bot quitado"
          ;;
        "systemd relay-poll")
          systemctl --user disable --now relay-poll.timer >/dev/null 2>&1 || true
          rm -f "$unit_dir/relay-poll.service" "$unit_dir/relay-poll.timer"
          systemctl --user daemon-reload >/dev/null 2>&1 || true
          log_ok "timer relay-poll quitado"
          ;;
      esac
    done <"$manifest"
    rm "$manifest"
  fi
  log_info "se conservan $(relay_config_dir) y $(relay_state_dir); borralos a mano si querés"
  exit 0
fi

# --- dependencias ---------------------------------------------------------------
missing=0
dep_hint() { # <cmd> → cómo instalarlo en este sistema
  local pkg=$1
  [[ $pkg == flock ]] && pkg=util-linux
  if [[ $(uname -s) == Darwin ]]; then
    printf 'brew install %s' "$pkg"
  elif has_cmd apt-get; then
    printf 'sudo apt install %s' "$pkg"
  elif has_cmd dnf; then
    printf 'sudo dnf install %s' "$pkg"
  else
    printf 'instalá %s' "$pkg"
  fi
}
check_dep() { # <cmd> <required|recommended> <para qué>
  if has_cmd "$1"; then
    log_ok "$1"
  elif [[ $2 == required ]]; then
    log_err "$1 — requerido ($3): $(dep_hint "$1")"
    missing=1
  else
    log_warn "$1 — recomendado ($3): $(dep_hint "$1")"
  fi
}

if ((wizard)); then ui_title "Revisando lo necesario"; else log_head "Dependencias ($node)"; fi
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
((missing == 0)) || die "faltan dependencias requeridas: instalalas y volvé a correr el instalador"
if ((check_only)); then exit 0; fi
if ((wizard)); then
  wiz_rest
  ui_title "Instalando"
fi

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
# los comandos arrancan con `#!/usr/bin/env bash`: el bash del PATH tiene que ser >= 5
path_bash=$(env bash -c 'echo "${BASH_VERSINFO[0]}"' 2>/dev/null || echo 0)
if ((path_bash < 5)); then
  log_warn "el bash del PATH ($(command -v bash)) es anterior a 5: poné el de Homebrew antes en el PATH (p. ej. /opt/homebrew/bin)"
fi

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
  log_ok "machine.conf creado (NODE=$node)"
fi
chmod 600 "$conf"
if ((wizard)); then
  config_file_set "$conf" NODE "$node"
  wiz_apply_conf "$conf"
  unset _RELAY_MACHINE_LOADED
  config_load_machine
  log_ok "machine.conf actualizado con tus respuestas"
fi

# --- estado -----------------------------------------------------------------------
state=$(relay_state_dir)
mkdir -p "$state"/{logs,locks,jobs,queue/pending,queue/running,queue/done}
log_ok "estado en $state"

# --- agentes (opcional) -------------------------------------------------------------
if ((with_agents)); then
  log_head "Agentes"
  config_load_machine
  RELAY_BACKUP_STAMP=$(date +%Y%m%d-%H%M%S)
  export RELAY_BACKUP_STAMP
  ws_root=$(cfg_path WORKSPACES_ROOT)
  mkdir -p "$ws_root"
  ws_root=$(cd "$ws_root" && pwd -P)
  for name in $(agents_available); do
    agent_load "$name"
    if ! has_cmd "$AGENT_BIN"; then
      log_warn "$name: $AGENT_BIN no está instalado; lo salteo"
      continue
    fi
    agent_link_skills
    agent_preflight "$ws_root"
  done
fi

# --- bot de Telegram (opcional, remoto) ----------------------------------------------
if ((with_bot)); then
  log_head "relay-bot (systemd --user)"
  has_cmd systemctl || die "no hay systemctl: el servicio del bot requiere systemd"
  config_load_machine
  mkdir -p "$unit_dir"
  render_template "$RELAY_HOME/templates/systemd/relay-bot.service" \
    BIN_DIR "$(cd "$bin_dir" && pwd -P)" PATH "$PATH" >"$unit_dir/relay-bot.service"
  manifest_add "systemd relay-bot"
  systemctl --user daemon-reload
  log_ok "unidad en $unit_dir/relay-bot.service"
  if [[ -z $(cfg TELEGRAM_BOT_TOKEN) || -z $(cfg TELEGRAM_CHAT_ID) ]]; then
    log_warn "faltan TELEGRAM_BOT_TOKEN/TELEGRAM_CHAT_ID en $conf: completalos (relay-bot chat-id ayuda)"
    log_warn "y después: systemctl --user enable --now relay-bot"
  else
    systemctl --user enable relay-bot.service >/dev/null 2>&1
    systemctl --user restart relay-bot.service
    log_ok "relay-bot activo (logs: journalctl --user -u relay-bot)"
    if ((tg_test)); then
      if "$bin_dir/relay-bot" test >/dev/null 2>&1; then log_ok "te mandé un mensaje de prueba por Telegram"; else log_warn "no pude mandar el mensaje de prueba (relay-bot test)"; fi
    fi
  fi
  if ((!wizard)) && has_cmd loginctl && [[ $(loginctl show-user "$USER" -p Linger --value 2>/dev/null) != yes ]]; then
    log_warn "sin linger, el bot se detiene al cerrar sesión: sudo loginctl enable-linger $USER"
  fi
fi

# --- timer de poll (opcional, remoto) -------------------------------------------------
if ((with_poll)); then
  log_head "relay-poll.timer (systemd --user)"
  has_cmd systemctl || die "no hay systemctl: el timer de poll requiere systemd"
  config_load_machine
  interval=$(cfg_int POLL_INTERVAL)
  ((interval >= 60)) || die "POLL_INTERVAL tiene que ser >= 60 (segundos)"
  mkdir -p "$unit_dir"
  render_template "$RELAY_HOME/templates/systemd/relay-poll.service" \
    BIN_DIR "$(cd "$bin_dir" && pwd -P)" PATH "$PATH" >"$unit_dir/relay-poll.service"
  render_template "$RELAY_HOME/templates/systemd/relay-poll.timer" INTERVAL "$interval" >"$unit_dir/relay-poll.timer"
  manifest_add "systemd relay-poll"
  systemctl --user daemon-reload
  systemctl --user enable relay-poll.timer >/dev/null 2>&1
  systemctl --user restart relay-poll.timer
  log_ok "relay-poll cada ${interval}s (logs: journalctl --user -u relay-poll)"
  if ((!wizard)) && has_cmd loginctl && [[ $(loginctl show-user "$USER" -p Linger --value 2>/dev/null) != yes ]]; then
    log_warn "sin linger, el timer se detiene al cerrar sesión: sudo loginctl enable-linger $USER"
  fi
fi

if ((do_linger)); then
  log_head "linger"
  if sudo loginctl enable-linger "$USER"; then log_ok "linger activo: los servicios siguen al cerrar la sesión"; else log_warn "no se pudo; después: sudo loginctl enable-linger $USER"; fi
fi

# lo que quedó decidido (por flags o por el asistente), para que relay update lo repita
saved=(--node "$node")
((with_agents)) && saved+=(--agents)
((with_poll)) && saved+=(--poll)
((with_bot)) && saved+=(--bot)
((bin_given)) && saved+=(--bin-dir "$bin_dir")
printf '%s\n' "${saved[@]}" >"$state/install-args"
log_ok "relay $RELAY_VERSION instalado ($(git -C "$RELAY_HOME" rev-parse --short HEAD 2>/dev/null || echo "sin git") en $RELAY_HOME)"
if ((wizard)); then
  wiz_next_steps
else
  log_info "verificalo con: relay doctor$([[ $node == local ]] && printf ' --remote')"
fi
