#!/usr/bin/env bats
# install.sh

load helpers

setup() {
  setup_env
  export BIN=$TEST_ROOT/bin
}

@test "instala symlinks, machine.conf (600) y directorios de estado" {
  run "$RELAY_HOME/install.sh" --bin-dir "$BIN"
  [ "$status" -eq 0 ]
  [ -L "$BIN/relay" ]
  [ "$(readlink "$BIN/relay")" = "$RELAY_HOME/bin/relay" ]
  conf=$RELAY_CONFIG_DIR/machine.conf
  grep -q '^NODE=local' "$conf"
  mode=$(stat -c '%a' "$conf" 2>/dev/null || stat -f '%Lp' "$conf")
  [ "$mode" = 600 ]
  [ -d "$RELAY_STATE_DIR/queue/pending" ]
  [ -d "$RELAY_STATE_DIR/locks" ]
  # el symlink funciona y resuelve RELAY_HOME
  run env -u RELAY_HOME "$BIN/relay" --version
  [ "$status" -eq 0 ]
}

@test "es idempotente y no pisa machine.conf existente" {
  "$RELAY_HOME/install.sh" --bin-dir "$BIN" 2>/dev/null
  echo 'MAX_WORKERS=7' >>"$RELAY_CONFIG_DIR/machine.conf"
  run "$RELAY_HOME/install.sh" --bin-dir "$BIN" --node remote
  [ "$status" -eq 0 ] || [[ $output == *"flock"* ]]
  grep -q '^MAX_WORKERS=7' "$RELAY_CONFIG_DIR/machine.conf"
}

@test "no pisa un archivo que no es symlink" {
  mkdir -p "$BIN"
  echo mio >"$BIN/relay"
  run "$RELAY_HOME/install.sh" --bin-dir "$BIN"
  [ "$status" -ne 0 ]
  [[ $output == *"no es un symlink"* ]]
  [ "$(cat "$BIN/relay")" = mio ]
}

@test "--check no modifica nada" {
  run "$RELAY_HOME/install.sh" --check --bin-dir "$BIN"
  [ "$status" -eq 0 ]
  [ ! -e "$BIN" ]
  [ ! -e "$RELAY_CONFIG_DIR/machine.conf" ]
}

@test "--agents enlaza skills y configura confianza solo de agentes instalados; --uninstall revierte" {
  setup_fakes   # trae un `claude` falso en PATH
  # PATH controlado: sin el codex real que pueda tener la máquina
  local p d
  p="$RELAY_HOME/tests/fakes"
  for d in bash git jq; do p+=":$(dirname "$(command -v "$d")")"; done
  PATH="$p:/usr/bin:/bin" run "$RELAY_HOME/install.sh" --bin-dir "$BIN" --agents
  [ "$status" -eq 0 ]
  [[ $output == *"codex: codex no está instalado"* ]]
  [ -L "$HOME/.claude/skills/relay-protocol" ]
  root=$(cd "$HOME/Documents/Workspace" && pwd -P)
  [ "$(jq -r --arg p "$root" '.projects[$p].hasTrustDialogAccepted' "$HOME/.claude.json")" = true ]
  [ ! -e "$HOME/.codex/config.toml" ]
  run "$RELAY_HOME/install.sh" --uninstall --bin-dir "$BIN"
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/.claude/skills/relay-protocol" ]
  [ ! -e "$BIN/relay" ]
  [ "$(jq -r --arg p "$root" '.projects[$p].hasTrustDialogAccepted // "none"' "$HOME/.claude.json")" = none ]
  [ -f "$RELAY_CONFIG_DIR/machine.conf" ]
}
