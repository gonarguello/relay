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

# relay_source — repo de relay de prueba con el árbol actual (get.sh lo clona como si fuera GitHub)
relay_source() {
  SRC=$TEST_ROOT/relay-src
  mkdir -p "$SRC"
  tar -C "$RELAY_HOME" --exclude .git -cf - . | tar -C "$SRC" -xf -
  git -C "$SRC" init -q
  git -C "$SRC" add -A
  git -C "$SRC" commit -q -m "relay"
  mkdir -p "$TEST_ROOT/share"
  export RELAY_REPO=$SRC RELAY_DIR=$(cd -P "$TEST_ROOT/share" && pwd)/relay   # ruta física (/var → /private/var)
}

@test "get.sh por un pipe clona relay, corre install.sh y guarda las opciones" {
  relay_source
  run sh -c "cat '$RELAY_HOME/get.sh' | sh -s -- --bin-dir '$BIN'"
  [ "$status" -eq 0 ]
  [[ $output == *"clonando relay en $RELAY_DIR"* ]]
  [ "$(readlink "$BIN/relay")" = "$RELAY_DIR/bin/relay" ]
  [ "$(cat "$RELAY_STATE_DIR/install-args" | paste -sd' ' -)" = "--node local --bin-dir $BIN" ]
  # de nuevo: actualiza el clone en vez de clonar
  echo "# nuevo" >>"$SRC/README.md" && git -C "$SRC" commit -q -am "nuevo"
  run sh "$RELAY_HOME/get.sh" --bin-dir "$BIN"
  [ "$status" -eq 0 ]
  [[ $output == *"actualizando $RELAY_DIR"* ]]
  [ "$(git -C "$RELAY_DIR" rev-parse HEAD)" = "$(git -C "$SRC" rev-parse HEAD)" ]
  # con cambios locales no lo toca
  echo x >>"$RELAY_DIR/README.md"
  run sh "$RELAY_HOME/get.sh" --bin-dir "$BIN"
  [ "$status" -ne 0 ]
  [[ $output == *"tiene cambios locales"* ]]
}

@test "relay update trae lo nuevo y repite la instalación con las mismas opciones" {
  relay_source
  sh "$RELAY_HOME/get.sh" --bin-dir "$BIN" >/dev/null 2>&1
  run env -u RELAY_HOME "$BIN/relay" update
  [ "$status" -eq 0 ]
  [[ $output == *"ya está al día"* ]]
  echo "# nuevo" >>"$SRC/README.md" && git -C "$SRC" commit -q -am "nuevo"
  run env -u RELAY_HOME "$BIN/relay" update
  [ "$status" -eq 0 ]
  [[ $output == *"(1 commit(s))"* ]]
  [[ $output == *"reinstalando: install.sh --node local --bin-dir $BIN"* ]]
  [[ $output == *"instalado"* ]]
  [ "$(git -C "$RELAY_DIR" rev-parse HEAD)" = "$(git -C "$SRC" rev-parse HEAD)" ]
  echo x >>"$RELAY_DIR/README.md"
  run env -u RELAY_HOME "$BIN/relay" update
  [ "$status" -ne 0 ]
  [[ $output == *"tiene cambios locales"* ]]
}

# --- asistente -------------------------------------------------------------------------

wizard_env() {
  export FAKE_HC_DIR=$TEST_ROOT/fakehc RELAY_HC_BIN=$RELAY_HOME/tests/fakes/hc RELAY_UI_FORCE=1
  mkdir -p "$FAKE_HC_DIR" "$TEST_ROOT/sysbin"
  # systemctl y loginctl falsos: los servicios de usuario no se tocan de verdad
  printf '#!/bin/sh\necho "$*" >>"%s/systemctl.log"\nexit 0\n' "$TEST_ROOT" >"$TEST_ROOT/sysbin/systemctl"
  printf '#!/bin/sh\necho yes\n' >"$TEST_ROOT/sysbin/loginctl"
  chmod +x "$TEST_ROOT/sysbin/"*
  # PATH mínimo: sin los agentes reales de la máquina (solo el claude falso)
  export PATH="$TEST_ROOT/sysbin:$RELAY_HOME/tests/fakes:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  ! command -v codex >/dev/null
}

@test "asistente en la computadora: rol, carpeta, server de hc y agentes" {
  wizard_env
  echo '{"machines":[{"name":"iris","state":"connected"}]}' >"$FAKE_HC_DIR/machines.json"
  # rol 1 · carpeta default · server 1 (iris) · preparar agentes: sí
  run "$RELAY_HOME/install.sh" --bin-dir "$BIN" <<<$'1\n\n\n\n'
  [ "$status" -eq 0 ]
  conf=$RELAY_CONFIG_DIR/machine.conf
  grep -q '^NODE="local"' "$conf"
  grep -q '^REMOTE_MACHINE="iris"' "$conf"
  grep -q '^DEFAULT_AGENT="claude"' "$conf"
  grep -q '^WORKSPACES_ROOT="~/Documents/Workspace"' "$conf"
  [ -L "$HOME/.claude/skills/relay-protocol" ]
  [ "$(paste -sd' ' - <"$RELAY_STATE_DIR/install-args")" = "--node local --agents --bin-dir $BIN" ]
  [[ $output == *"En iris, instalá relay con el mismo comando"* ]]
  [[ $output == *"relay doctor --remote"* ]]
  # de nuevo: lo configurado es el default (Enter a todo)
  run "$RELAY_HOME/install.sh" --bin-dir "$BIN" <<<$'\n\n\n\n'
  [ "$status" -eq 0 ]
  grep -q '^REMOTE_MACHINE="iris"' "$conf"
}

@test "asistente en el server: agentes, timer, Telegram (token y chat detectado) y bot" {
  wizard_env
  export FAKE_TG_DIR=$TEST_ROOT/faketg RELAY_CURL_BIN=$RELAY_HOME/tests/fakes/curl
  mkdir -p "$FAKE_TG_DIR"
  echo '[{"update_id":5,"message":{"message_id":1,"chat":{"id":42,"type":"private"},"from":{"id":42,"username":"gon"},"text":"hola"}}]' \
    >"$FAKE_TG_DIR/updates.json"
  # rol 2 · carpeta · agentes sí · 3 en paralelo · timer sí · Telegram sí · token malo, bueno · Enter · soy yo
  run "$RELAY_HOME/install.sh" --bin-dir "$BIN" <<<$'2\n\n\n3\n\n\nmalo\n123:abc_DEF\n\n\n'
  [ "$status" -eq 0 ]
  conf=$RELAY_CONFIG_DIR/machine.conf
  grep -q '^NODE="remote"' "$conf"
  grep -q '^MAX_WORKERS="3"' "$conf"
  grep -q '^DEFAULT_REVIEWER_AGENT="claude"' "$conf"
  grep -q '^TELEGRAM_BOT_TOKEN="123:abc_DEF"' "$conf"
  grep -q '^TELEGRAM_CHAT_ID="42"' "$conf"
  [ "$(stat -c '%a' "$conf" 2>/dev/null || stat -f '%Lp' "$conf")" = 600 ]
  [[ $output != *"abc_DEF"* ]]
  [[ $output == *"eso no parece un token"* ]]
  [[ $output == *"bot @relay_test_bot"* ]]
  [[ $output == *"¿Sos @gon?"* ]]
  [[ $output == *"mensaje de prueba"* ]]
  # el update leído se confirma para que el bot no lo procese
  grep -q 'getUpdates {"offset":6' "$FAKE_TG_DIR/calls.log"
  grep -q '"chat_id":42' "$FAKE_TG_DIR/calls.log"
  grep -q 'enable relay-poll.timer' "$TEST_ROOT/systemctl.log"
  grep -q 'restart relay-bot.service' "$TEST_ROOT/systemctl.log"
  [ "$(paste -sd' ' - <"$RELAY_STATE_DIR/install-args")" = "--node remote --agents --poll --bot --bin-dir $BIN" ]
}

@test "--yes instala sin preguntar con lo detectado" {
  wizard_env
  run "$RELAY_HOME/install.sh" --yes --bin-dir "$BIN" </dev/null
  [ "$status" -eq 0 ]
  [ -f "$RELAY_CONFIG_DIR/machine.conf" ]
  [[ $output == *"relay está instalado"* ]]
}
