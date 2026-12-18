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
