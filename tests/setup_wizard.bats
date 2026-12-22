#!/usr/bin/env bats
# relay setup como asistente: repos, validación sugerida, review, tracker, commit en la rama
# base de docs (aunque el checkout esté en otra rama) y vínculo del grupo de Telegram.

load helpers

setup() {
  setup_env
  make_workspace
  # proyecto sin configurar todavía
  git -C "$WS/acme-docs" rm -q -r .relay
  git -C "$WS/acme-docs" commit -q -m "sin relay"
  git -C "$WS/acme-docs" push -q 2>/dev/null
  printf '{"scripts":{"lint":"eslint .","test":"vitest","dev":"vite"}}\n' >"$WS/acme-api/package.json"
  printf 'check:\n\ttrue\n' >"$WS/acme-web/Makefile"
  export RELAY_UI_FORCE=1
}

origin_conf() { git -C "$WS/acme-docs" fetch -q && git -C "$WS/acme-docs" show "origin/main:.relay/$1"; }

@test "asistente: repos, validación sugerida, app, review de una persona, Jira y commit" {
  cd "$WS"
  # todos · base · api (sugerido) · web (sugerido) · app · persona · @ana-dev · fin ·
  # Jira · URL · clave · estado · commit
  run "$RELAY" setup <<<$'\n\n\n\nnpm run dev\n2\nana-dev\n\n1\nhttps://acme.atlassian.net/\nACME\nDone\n\n'
  [ "$status" -eq 0 ]
  [[ $output == *"Docs: acme-docs · código: acme-api acme-web"* ]]
  [[ $output == *"relay pr <TICKET> --reviewer ana-dev"* ]]
  conf=$(origin_conf project.conf)
  grep -q '^REPOS="acme-api:api acme-web:web"' <<<"$conf"
  grep -q '^VALIDATE_STANDARD_api="npm run lint && npm test"' <<<"$conf"
  grep -q '^VALIDATE_STANDARD_web="make check"' <<<"$conf"
  grep -q '^START_CMD="npm run dev"' <<<"$conf"
  grep -q '^REVIEW_MODE="other"' <<<"$conf"
  grep -q '^TRACKER="jira"' <<<"$conf"
  grep -q '^TRACKER_PROJECT="ACME"' <<<"$conf"
  grep -q '^TRACKER_URL_TEMPLATE="https://acme.atlassian.net/browse/{TICKET}"' <<<"$conf"
  grep -q '^TRACKER_DONE_STATUS="Done"' <<<"$conf"
  origin_conf team.conf | grep -q '^ana-dev=ana-dev$'
  [ "$(git -C "$WS/acme-docs" log -1 --format=%s origin/main)" = "chore(relay): configuración del proyecto para relay" ]
  # la config sirve: relay la lee
  run "$RELAY" status --no-gh
  [ "$status" -eq 0 ]
  # nota para los agentes en la raíz del workspace (no es un repo)
  grep -q 'usá la skill `relay`' "$WS/AGENTS.md"
  grep -q 'acme-docs/tickets/<TICKET>/spec.md' "$WS/CLAUDE.md"

  # de nuevo, Enter a todo: lo existente es el default y no hay nada que commitear
  before=$(git -C "$WS/acme-docs" rev-parse origin/main)
  run "$RELAY" setup <<<$'\n\n\n\n\n\n\n\n\n\n\n\n'
  [ "$status" -eq 0 ]
  [[ $output == *"Ya hay configuración"* ]]
  git -C "$WS/acme-docs" fetch -q
  [ "$(git -C "$WS/acme-docs" rev-parse origin/main)" = "$before" ]
  grep -q '^VALIDATE_STANDARD_api="npm run lint && npm test"' "$WS/acme-docs/.relay/project.conf"
}

@test "nota de agentes: respeta lo que ya hay en CLAUDE.md, se actualiza sin duplicarse y se puede rechazar" {
  printf '# Mis reglas\n\nNo tocar prod.\n' >"$WS/CLAUDE.md"
  cd "$WS"
  # todos · base · api · web · app · agentes · sin personas · sin tracker · commit · nota: sí
  run "$RELAY" setup <<<$'\n\n\n\n\n1\n\n3\n\ns\n'
  [ "$status" -eq 0 ]
  [ "$(head -1 "$WS/CLAUDE.md")" = "# Mis reglas" ]
  grep -q 'No tocar prod.' "$WS/CLAUDE.md"
  grep -q 'usá la skill `relay`' "$WS/CLAUDE.md"
  # el bloque viejo se reemplaza (no se duplica) y ya no se pregunta
  sed -i.bak 's/usá la skill `relay`/texto viejo/' "$WS/CLAUDE.md" && rm -f "$WS/CLAUDE.md.bak"
  run "$RELAY" setup <<<$'\n\n\n\n\n\n\n\n\n\n\n'
  [ "$status" -eq 0 ]
  [ "$(grep -c 'relay:begin' "$WS/CLAUDE.md")" -eq 1 ]
  grep -q 'usá la skill `relay`' "$WS/CLAUDE.md"
  ! grep -q 'texto viejo' "$WS/CLAUDE.md"
  grep -q 'No tocar prod.' "$WS/CLAUDE.md"
}

@test "nota de agentes: no se escribe si el humano dice que no" {
  cd "$WS"
  run "$RELAY" setup <<<$'\n\n\n\n\n1\n\n3\n\nn\n'
  [ "$status" -eq 0 ]
  [ ! -e "$WS/AGENTS.md" ]
  [ ! -e "$WS/CLAUDE.md" ]
}

@test "asistente con docs en otra rama: commitea en la rama base sin tocar el checkout" {
  git -C "$WS/acme-docs" checkout -q -b task/ACME-9
  cd "$WS"
  # todos · base · api: no validar · web · sin app · agentes · sin personas · sin tracker · commit
  run "$RELAY" setup <<<$'\n\n-\n\n\n1\n\n3\n\n'
  [ "$status" -eq 0 ]
  [ "$(current_branch "$WS/acme-docs")" = task/ACME-9 ]
  [ ! -e "$WS/acme-docs/.relay" ]
  conf=$(origin_conf project.conf)
  grep -q '^VALIDATE_STANDARD_api=""' <<<"$conf"
  grep -q '^REVIEW_MODE="self"' <<<"$conf"
  grep -q '^TRACKER="none"' <<<"$conf"
  [ -z "$(git -C "$WS/acme-docs" worktree list | grep -v "$WS/acme-docs ")" ]
}

@test "sin terminal genera la config con lo detectado, como antes" {
  cd "$WS"
  run env -u RELAY_UI_FORCE "$RELAY" setup
  [ "$status" -eq 0 ]
  grep -q 'REPOS="acme-api:api acme-web:web"' "$WS/acme-docs/.relay/project.conf"
}

@test "grupo de Telegram: relay setup --telegram da un código y el bot vincula el grupo" {
  setup_fakes
  export FAKE_TG_DIR=$TEST_ROOT/faketg RELAY_CURL_BIN=$RELAY_HOME/tests/fakes/curl
  export RELAY_NODE=remote RELAY_PAIR_POLL=0.2 RELAY_PAIR_TRIES=100
  mkdir -p "$FAKE_TG_DIR" "$RELAY_CONFIG_DIR" "$TEST_ROOT/sysbin"
  printf '#!/bin/sh\nexit 3\n' >"$TEST_ROOT/sysbin/systemctl" && chmod +x "$TEST_ROOT/sysbin/systemctl"
  export PATH="$TEST_ROOT/sysbin:$PATH"
  printf 'TELEGRAM_BOT_TOKEN=123:abc_DEF\nTELEGRAM_CHAT_ID=42\n' >"$RELAY_CONFIG_DIR/machine.conf"
  chmod 600 "$RELAY_CONFIG_DIR/machine.conf"
  # la config del proyecto ya está en origin
  cd "$WS" && "$RELAY" setup <<<$'\n\n\n\n\n1\n\n3\n\n\n' >/dev/null 2>&1

  (cd "$WS" && "$RELAY" setup --telegram <<<$'s\n' >"$TEST_ROOT/setup.out" 2>&1) &
  pid=$!
  for _ in $(seq 50); do [ -f "$RELAY_STATE_DIR/bot/pair.json" ] && break; sleep 0.1; done
  code=$(jq -r .code "$RELAY_STATE_DIR/bot/pair.json")
  grp='"chat":{"id":-100123,"type":"group","title":"acme dev"}'
  # otro miembro no puede; código equivocado se ignora; el dueño con el código, sí
  printf '[{"update_id":1,"message":{"message_id":7,%s,"from":{"id":77},"text":"/vincular@relay_test_bot %s"}},
           {"update_id":2,"message":{"message_id":8,%s,"from":{"id":42},"text":"/vincular 0000x"}},
           {"update_id":3,"message":{"message_id":9,%s,"from":{"id":42},"text":"/vincular@relay_test_bot %s"}}]\n' \
    "$grp" "$code" "$grp" "$grp" "$code" >"$FAKE_TG_DIR/updates.json"
  "$RELAY_HOME/bin/relay-bot" poll
  wait "$pid"
  out=$(cat "$TEST_ROOT/setup.out")
  [[ $out == *"/vincular@relay_test_bot $code"* ]]
  [[ $out == *"grupo «acme dev» vinculado a acme"* ]]
  grep -q '^TELEGRAM_CHAT_acme="-100123"' "$RELAY_CONFIG_DIR/machine.conf"
  [ "$(stat -c '%a' "$RELAY_CONFIG_DIR/machine.conf" 2>/dev/null || stat -f '%Lp' "$RELAY_CONFIG_DIR/machine.conf")" = 600 ]
  texts=$(grep '^sendMessage ' "$FAKE_TG_DIR/calls.log" | sed 's/^sendMessage //' | jq -r .text)
  [[ $texts == *"Solo el dueño del bot puede vincular un grupo."* ]]
  [[ $texts == *"Este grupo queda vinculado al proyecto acme"* ]]
  # ahora las preguntas del proyecto van al grupo
  run "$RELAY_HOME/bin/relay-worker" tg-info acme
  [ "$(jq -r .group <<<"$output")" = -100123 ]
}
