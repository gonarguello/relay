#!/usr/bin/env bats
# Preguntas de los agentes (§10.4–§10.5): relay-ask, diálogo nativo, respuesta en caliente,
# respuesta en la ventana, timeout → estacionado → reply en frío → resume.

load helpers

setup() {
  setup_env
  setup_fakes
  make_workspace
  ready_ticket ACME-1
  export RELAY_WORKSPACES_ROOT=$TEST_ROOT/remote
  export RELAY_NODE=remote
  export RELAY_NO_DRAIN=1
  export RELAY_REPLY_WAIT=15
  export RELAY_PARK_ESC_SLEEP=0.2
  W="$RELAY_HOME/bin/relay-worker"
  RWS=$RELAY_WORKSPACES_ROOT/acme
}

teardown() {
  for p in "$FAKE_HC_DIR"/terms/*.pid; do [[ -f $p ]] && kill "$(cat "$p")" 2>/dev/null || true; done
}

enqueue_ticket() {
  "$W" enqueue implement TICKET=ACME-1 WORKSPACE=acme BRANCH=feat/ACME-1 \
    AGENT="${1:-claude}" DOCS_URL="$REMOTES/acme-docs.git" REPO_URLS="$(repo_urls)"
}

# wait_for <segundos> <comando…>
wait_for() {
  local n=$(($1 * 5))
  shift
  for _ in $(seq "$n"); do "$@" && return 0; sleep 0.2; done
  return 1
}

idle_seen() { [[ -n $(jq -r '.turn_at // empty' "$1" 2>/dev/null) ]]; }
ask_notified() { [[ -f $1 ]] && [[ $(jq -r .notified "$1") == true ]]; }

with_telegram() {
  mkdir -p "$RELAY_CONFIG_DIR"
  printf 'TELEGRAM_BOT_TOKEN=x\nTELEGRAM_CHAT_ID=1\n' >"$RELAY_CONFIG_DIR/machine.conf"
  chmod 600 "$RELAY_CONFIG_DIR/machine.conf"
}

@test "relay-ask fuera de un job pide preguntar en la respuesta" {
  run env -u RELAY_JOB_ID "$RELAY_HOME/bin/relay-ask" "¿Algo?"
  [ "$status" -eq 0 ]
  [[ $output == *"No estás dentro de un job de relay"* ]]
}

@test "relay-ask registra la pregunta, no bloquea y no acepta dos a la vez" {
  export RELAY_JOB_ID=j20260101T000000Z-abcd RELAY_TICKET=ACME-1
  run "$RELAY_HOME/bin/relay-ask" "¿En qué moneda?" ARS USD
  [ "$status" -eq 0 ]
  [[ $output == *"Pregunta registrada (j20260101T000000Z-abcd-1)"*"Terminá tu turno"* ]]
  f=$RELAY_STATE_DIR/jobs/$RELAY_JOB_ID/ask.json
  [ "$(jq -r .question "$f")" = "¿En qué moneda?" ]
  [ "$(jq -c .options "$f")" = '["ARS","USD"]' ]
  [ "$(jq -r .via "$f")" = relay-ask ]
  run "$RELAY_HOME/bin/relay-ask" "¿Otra?"
  [[ $output == *"Ya hay una pregunta tuya esperando"* ]]
  RELAY_JOB_ID='x; rm -rf /' run "$RELAY_HOME/bin/relay-ask" "¿?"
  [ "$status" -ne 0 ]
}

@test "parse_native_question separa pregunta y opciones" {
  source "$RELAY_HOME/lib/common.sh"
  source "$RELAY_HOME/lib/config.sh"
  source "$RELAY_HOME/lib/ask.sh"
  run parse_native_question "answer: ¿Usamos IVA (21%) en el total? (Sí · No · Depende)"
  [ "$(jq -r .question <<<"$output")" = "¿Usamos IVA (21%) en el total?" ]
  [ "$(jq -c .options <<<"$output")" = '["Sí","No","Depende"]' ]
  run parse_native_question "answer: ¿Algo?"
  [ "$(jq -c .options <<<"$output")" = '[]' ]
}

@test "relay-ask: la respuesta se entrega en caliente y el agente sigue" {
  with_telegram
  export FAKE_AGENT_MODE=ask
  id=$(enqueue_ticket)
  "$W" run-slot 1 &
  slot=$!
  wait_for 20 ask_notified "$RELAY_STATE_DIR/jobs/$id/ask.json"
  run "$W" asks
  [[ $output == "$id-1"$'\t'"ACME-1"$'\t'"¿En qué moneda?" ]]
  run "$W" reply ACME-1 "USD, siempre"
  [ "$status" -eq 0 ]
  [[ $output == *"respuesta entregada al agente"* ]]
  wait "$slot"
  [ "$(cat "$RELAY_STATE_DIR/jobs/$id/result")" = finished ]
  grep -q 'Respuesta del humano a tu pregunta: USD, siempre' "$FAKE_HC_DIR/agent.answer"
  h=$RELAY_STATE_DIR/jobs/$id/asks/$id-1.json
  [ "$(jq -r .state "$h")" = answered ]
  [ "$(jq -r .answered_via "$h")" = cli ]
  # el turno se lee bien aunque kind y msg vengan vacíos (regresión: TAB juntaba campos)
  [ "$(jq -r .turn_at "$h")" = 1 ]
  # notificaciones para Telegram: pregunta, resuelta, fin
  types=$(cat "$RELAY_STATE_DIR"/notify/*.json | jq -r .type | tr '\n' ' ')
  [[ $types == *question*resolved*info* ]]
}

@test "diálogo nativo: elige la opción que coincide" {
  export FAKE_AGENT_MODE=native
  id=$(enqueue_ticket)
  "$W" run-slot 1 &
  slot=$!
  wait_for 20 test -f "$RELAY_STATE_DIR/jobs/$id/ask.json"
  [ "$(jq -c .options "$RELAY_STATE_DIR/jobs/$id/ask.json")" = '["ARS","USD"]' ]
  [ "$(jq -r .via "$RELAY_STATE_DIR/jobs/$id/ask.json")" = native ]
  run "$W" reply --via telegram ACME-1 usd
  [[ $output == *"entregada"* ]]
  wait "$slot"
  [ "$(cat "$FAKE_HC_DIR/agent.answer")" = "down enter" ]
  [ "$(jq -r .answered_via "$RELAY_STATE_DIR/jobs/$id/asks/$id-1.json")" = telegram ]
}

@test "diálogo nativo: texto libre va por 'Type something else'" {
  export FAKE_AGENT_MODE=native
  id=$(enqueue_ticket)
  "$W" run-slot 1 &
  slot=$!
  wait_for 20 test -f "$RELAY_STATE_DIR/jobs/$id/ask.json"
  "$W" reply ACME-1 "En euros"
  wait "$slot"
  grep -qx 'En euros' "$FAKE_HC_DIR/agent.answer"
  grep -qx 'down down' "$FAKE_HC_DIR/agent.answer"
}

@test "diálogo nativo nuevo (descripciones y 'Chat about this'): opción y texto libre" {
  export FAKE_AGENT_MODE=native FAKE_DIALOG=v2
  id=$(enqueue_ticket)
  "$W" run-slot 1 &
  slot=$!
  wait_for 20 test -f "$RELAY_STATE_DIR/jobs/$id/ask.json"
  "$W" reply ACME-1 "En euros"
  wait "$slot"
  grep -qx 'En euros' "$FAKE_HC_DIR/agent.answer"
  grep -qx 'down down' "$FAKE_HC_DIR/agent.answer"
}

@test "respondida en la ventana: se cierra la pregunta y un reply tardío se rechaza" {
  export FAKE_AGENT_MODE=native
  id=$(enqueue_ticket)
  "$W" run-slot 1 &
  slot=$!
  wait_for 20 test -f "$RELAY_STATE_DIR/jobs/$id/ask.json"
  # el humano contesta en la terminal: el diálogo se cierra y el agente vuelve a trabajar
  echo '{"state":"working"}' >"$FAKE_HC_DIR/terms/acme-1.status"
  wait_for 20 test -f "$RELAY_STATE_DIR/jobs/$id/asks/$id-1.json"
  [ "$(jq -r .state "$RELAY_STATE_DIR/jobs/$id/asks/$id-1.json")" = window ]
  run "$W" reply --ask "$id-1" ACME-1 ARS
  [ "$status" -ne 0 ]
  [[ $output == *"ya fue respondida o cerrada (window)"* ]]
  "$W" cancel "$id"
  wait "$slot"
}

@test "relay-ask respondida en la ventana: el agente vuelve a trabajar sin cambiar el turn" {
  export FAKE_AGENT_MODE=ask
  id=$(enqueue_ticket)
  "$W" run-slot 1 &
  slot=$!
  wait_for 20 idle_seen "$RELAY_STATE_DIR/jobs/$id/ask.json"
  echo '{"state":"working"}' >"$FAKE_HC_DIR/terms/acme-1.status"   # turn sigue en 1 (como Codex)
  wait_for 20 test -f "$RELAY_STATE_DIR/jobs/$id/asks/$id-1.json"
  [ "$(jq -r .state "$RELAY_STATE_DIR/jobs/$id/asks/$id-1.json")" = window ]
  "$W" cancel "$id"
  wait "$slot"
}

@test "si el job termina con una pregunta abierta, se cierra" {
  export FAKE_AGENT_MODE=ask
  id=$(enqueue_ticket)
  "$W" run-slot 1 &
  slot=$!
  wait_for 20 ask_notified "$RELAY_STATE_DIR/jobs/$id/ask.json"
  echo finished >"$RELAY_STATE_DIR/jobs/$id/status"
  wait "$slot"
  [ ! -f "$RELAY_STATE_DIR/jobs/$id/ask.json" ]
  [ "$(jq -r .state "$RELAY_STATE_DIR/jobs/$id/asks/$id-1.json")" = closed ]
  [ -z "$("$W" asks)" ]
}

@test "timeout: el agente se estaciona; reply en frío guarda answer.md y retoma la sesión" {
  export FAKE_AGENT_MODE=ask RELAY_ASK_TIMEOUT=1
  id=$(enqueue_ticket)
  run "$W" run-slot 1
  [ "$status" -eq 0 ]
  [ "$(cat "$RELAY_STATE_DIR/jobs/$id/result")" = parked ]
  grep -q 'relay finish parked' "$FAKE_HC_DIR/terms/acme-1.sent" 2>/dev/null ||
    grep -q 'sin respuesta en 1s' "$RELAY_STATE_DIR/jobs/$id/log"
  [ "$(jq -r .state "$RELAY_STATE_DIR/jobs/$id/asks/$id-1.json")" = timeout ]
  git --git-dir="$REMOTES/acme-docs.git" show feat/ACME-1:tickets/ACME-1/question.md | grep -q moneda
  sid=$(cat "$RELAY_STATE_DIR/jobs/$id/session_id")
  # la sesión existe en este nodo → se retoma con --resume
  mkdir -p "$HOME/.claude/projects/x"
  : >"$HOME/.claude/projects/x/$sid.jsonl"
  unset RELAY_ASK_TIMEOUT
  run "$W" reply --ask "$id-1" --via telegram --by @juan ACME-1 "USD"
  [ "$status" -eq 0 ]
  [[ $output == *"respuesta guardada en answer.md; retomando"* ]]
  git --git-dir="$REMOTES/acme-docs.git" show feat/ACME-1:tickets/ACME-1/answer.md | grep -qx USD
  git --git-dir="$REMOTES/acme-docs.git" show feat/ACME-1:tickets/ACME-1/answer.md | grep -q 'vía telegram por @juan' 
  rid=$(basename "$(ls "$RELAY_STATE_DIR"/queue/pending/*.job)" .job)
  rid=${rid#*-}
  grep -q "RESUME_SESSION=\"$sid\"" "$RELAY_STATE_DIR"/queue/pending/*.job
  export FAKE_AGENT_MODE=ok
  run "$W" run-slot 1
  [ "$(cat "$RELAY_STATE_DIR/jobs/$rid/result")" = finished ]
  # segundo lanzamiento: --resume con la sesión anterior y el prompt de resume
  [ "$(grep -c '^acme-1|' "$FAKE_HC_DIR/runs.log")" -eq 2 ]
  grep -q -- "claude --dangerously-skip-permissions --resume $sid Usá la skill" "$FAKE_HC_DIR/runs.log"
  grep -q 'está en answer.md' "$FAKE_HC_DIR/runs.log"
}

@test "reply en frío sin sesión en el nodo: sesión nueva con los docs" {
  export FAKE_AGENT_MODE=ask RELAY_ASK_TIMEOUT=1
  id=$(enqueue_ticket)
  "$W" run-slot 1
  unset RELAY_ASK_TIMEOUT
  "$W" reply ACME-1 "USD"
  export FAKE_AGENT_MODE=ok
  "$W" run-slot 1
  [ "$(grep -c -- 'claude --dangerously-skip-permissions --session-id' "$FAKE_HC_DIR/runs.log")" -eq 2 ]
  ! grep -q -- '--resume' "$FAKE_HC_DIR/runs.log"
  grep -q 'no existe en este nodo' "$RELAY_STATE_DIR"/jobs/*/log
}

@test "reply sin pregunta pendiente ni ticket estacionado falla claro" {
  run "$W" reply ACME-1 "hola"
  [ "$status" -ne 0 ]
  [[ $output == *"no tiene jobs en este nodo"* ]]
  run "$W" reply ACME-1 ""
  [ "$status" -ne 0 ]
  run "$W" reply --ask 'x;y' ACME-1 hola
  [ "$status" -ne 0 ]
  [[ $output == *"id de pregunta inválido"* ]]
}
