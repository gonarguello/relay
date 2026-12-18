#!/usr/bin/env bats
# relay-worker de punta a punta con hc y agente falsos: clona, crea worktrees, lanza,
# supervisa y cierra el job según lo que reporte `relay finish`.

load helpers

setup() {
  setup_env
  setup_fakes
  make_workspace
  ready_ticket ACME-1
  export RELAY_WORKSPACES_ROOT=$TEST_ROOT/remote
  export RELAY_NODE=remote
  export RELAY_NO_DRAIN=1
  W="$RELAY_HOME/bin/relay-worker"
  RWS=$RELAY_WORKSPACES_ROOT/acme
}

teardown() {
  pkill -f "$FAKE_HC_DIR" 2>/dev/null || true
  for p in "$FAKE_HC_DIR"/terms/*.pid; do [[ -f $p ]] && kill "$(cat "$p")" 2>/dev/null || true; done
}

enqueue_ticket() {
  "$W" enqueue implement TICKET="${1:-ACME-1}" WORKSPACE=acme REPO="${2:-acme-api}" BRANCH="feat/${1:-ACME-1}" \
    AGENT=claude DOCS_URL="$REMOTES/acme-docs.git" REPO_URL="$REMOTES/acme-api.git"
}

@test "implement completo: clona, worktrees, lanza al agente y cierra con finished" {
  id=$(enqueue_ticket)
  run "$W" run-slot 1
  [ "$status" -eq 0 ]
  [ "$(cat "$RELAY_STATE_DIR/jobs/$id/result")" = finished ]
  # el trabajo del agente llegó a origin
  git --git-dir="$REMOTES/acme-api.git" log feat/ACME-1 --format=%s | grep -q 'trabajo del agente falso'
  # clones principales en la base y worktrees por ticket
  [ "$(current_branch "$RWS/acme-api")" = main ]
  [ "$(current_branch "$RWS/.worktrees/acme-api/ACME-1")" = feat/ACME-1 ]
  [ -f "$RWS/.worktrees/acme-docs/ACME-1/tickets/ACME-1/spec.md" ]
  # lanzamiento: nombre, cwd, labels, entorno y argv del adaptador
  RWS=$(cd "$RWS" && pwd -P)   # relay usa rutas físicas (/var → /private/var en macOS)
  line=$(grep '^acme-1|' "$FAKE_HC_DIR/runs.log")
  [[ $line == "acme-1|$RWS/.worktrees/acme-api/ACME-1|"* ]]
  [[ $line == *'"relay.ticket":"ACME-1"'* ]]
  [[ $line == *'"relay.role":"implement"'* ]]
  [[ $line == *"env RELAY_TICKET=ACME-1 RELAY_JOB_ID=$id RELAY_NODE=remote RELAY_WORKSPACE=acme claude --dangerously-skip-permissions --session-id "* ]]
  [[ $(cat "$RELAY_STATE_DIR/jobs/$id/session_id") =~ ^[0-9a-f-]{36}$ ]]
  grep -q 'skill `relay-protocol`' "$FAKE_HC_DIR/agent.log"
  [ "$(cat "$RELAY_STATE_DIR/jobs/$id/summary")" = "agente falso listo" ]
  # la cola quedó vacía
  [ -z "$(ls "$RELAY_STATE_DIR/queue/running")" ]
  [ -z "$(ls "$RELAY_STATE_DIR/queue/pending")" ]
}

@test "usa el space guardado como label herdr.space" {
  mkdir -p "$RELAY_STATE_DIR/spaces"
  echo spABC >"$RELAY_STATE_DIR/spaces/acme"
  enqueue_ticket >/dev/null
  "$W" run-slot 1
  grep -q '"herdr.space":"spABC"' "$FAKE_HC_DIR/runs.log"
}

@test "responde a un diálogo de arranque conocido y se libera al cancelar" {
  export FAKE_AGENT_MODE=hang
  mkdir -p "$FAKE_HC_DIR/terms"
  echo '{"state":"blocked","kind":"permission","msg":"trust this folder"}' >"$FAKE_HC_DIR/terms/acme-1.status"
  id=$(enqueue_ticket)
  "$W" run-slot 1 &
  slot=$!
  for _ in $(seq 50); do [[ -f $FAKE_HC_DIR/terms/acme-1.keys ]] && break; sleep 0.2; done
  [ "$(cat "$FAKE_HC_DIR/terms/acme-1.keys")" = "down enter" ]
  "$W" cancel "$id"
  wait "$slot"
  [ "$(cat "$RELAY_STATE_DIR/jobs/$id/result")" = failed ]
  grep -q 'diálogo conocido' "$RELAY_STATE_DIR/jobs/$id/log"
}

@test "si la terminal termina sin relay finish, el job falla" {
  export FAKE_AGENT_MODE=exit
  id=$(enqueue_ticket)
  "$W" run-slot 1
  [ "$(cat "$RELAY_STATE_DIR/jobs/$id/result")" = failed ]
  grep -q 'sin relay finish' "$RELAY_STATE_DIR/jobs/$id/log"
}

@test "un repo fuera de REPOS falla sin lanzar agente y el slot sigue con el próximo" {
  id1=$(enqueue_ticket ACME-1 acme-otro)
  sleep 1
  id2=$(enqueue_ticket ACME-1)
  "$W" run-slot 1
  [ "$(cat "$RELAY_STATE_DIR/jobs/$id1/result")" = failed ]
  [ "$(cat "$RELAY_STATE_DIR/jobs/$id2/result")" = finished ]
}

@test "falla claro si la rama no está en origin" {
  (cd "$WS" && "$RELAY" init ACME-9 api) 2>/dev/null   # sin push
  id=$("$W" enqueue implement TICKET=ACME-9 WORKSPACE=acme REPO=acme-api BRANCH=feat/ACME-9 \
    DOCS_URL="$REMOTES/acme-docs.git" REPO_URL="$REMOTES/acme-api.git")
  "$W" run-slot 1
  [ "$(cat "$RELAY_STATE_DIR/jobs/$id/result")" = failed ]
  grep -q 'no existe en origin' "$RELAY_STATE_DIR/jobs/$id/log"
}

@test "set-space guarda el id y etiqueta las terminales vivas del workspace" {
  export FAKE_AGENT_MODE=hang
  id=$(enqueue_ticket)
  "$W" run-slot 1 &
  slot=$!
  for _ in $(seq 50); do [[ -f $FAKE_HC_DIR/terms/acme-1.addr ]] && break; sleep 0.2; done
  run "$W" set-space acme spNEW
  [[ $output == *"1 terminal(es)"* ]]
  [ "$(jq -r '."herdr.space"' "$FAKE_HC_DIR/terms/acme-1.labels")" = spNEW ]
  "$W" cancel "$id"
  wait "$slot"
}

@test "lee la config nueva de origin aunque el clone remoto sea viejo" {
  # primer job: crea los clones "remotos"
  id=$(enqueue_ticket); "$W" run-slot 1
  # la config cambia en origin (nuevo repo en REPOS) y el clone remoto no hizo fetch
  sed -i.bak 's|^REPOS=.*|REPOS="acme-api:api acme-web:web acme-otro:otro"|' "$WS/acme-docs/.relay/project.conf"
  git -C "$WS/acme-docs" checkout -q main
  git -C "$WS/acme-docs" commit -q -am "otro repo"
  git -C "$WS/acme-docs" push -q origin main 2>/dev/null
  git -C "$RWS/acme-docs" checkout -q -b rama-de-otro-agente
  run_id=$("$W" enqueue implement TICKET=ACME-1 WORKSPACE=acme REPO=acme-otro BRANCH=feat/ACME-1 \
    DOCS_URL="$REMOTES/acme-docs.git" REPO_URL="$REMOTES/acme-api.git")
  "$W" run-slot 1
  # pasó la validación de REPOS (antes fallaba con "no está en REPOS")
  ! grep -q 'no está en REPOS' "$RELAY_STATE_DIR/jobs/$run_id/log"
  grep -q 'config del proyecto: acme-docs@origin' "$RELAY_STATE_DIR/jobs/$run_id/log"
}
