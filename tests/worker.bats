#!/usr/bin/env bats
# relay-worker de punta a punta con hc y agente falsos: clona, arma el directorio del
# ticket (un worktree por repo), lanza, supervisa y cierra según `relay finish`.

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
  for p in "$FAKE_HC_DIR"/terms/*.pid; do [[ -f $p ]] && kill "$(cat "$p")" 2>/dev/null || true; done
}

enqueue_ticket() {
  "$W" enqueue implement TICKET="${1:-ACME-1}" WORKSPACE=acme BRANCH="feat/${1:-ACME-1}" \
    AGENT=claude DOCS_URL="$REMOTES/acme-docs.git" REPO_URLS="$(repo_urls)"
}

@test "implement: directorio del ticket con todos los repos; se pushea solo lo tocado" {
  id=$(enqueue_ticket)
  run "$W" run-slot 1
  [ "$status" -eq 0 ]
  [ "$(cat "$RELAY_STATE_DIR/jobs/$id/result")" = finished ]
  RWS=$(cd "$RWS" && pwd -P)   # relay usa rutas físicas (/var → /private/var en macOS)
  T=$RWS/.worktrees/ACME-1
  # un worktree por repo, todos en la rama del ticket; clones principales sin tocar
  [ "$(current_branch "$T/acme-docs")" = feat/ACME-1 ]
  [ "$(current_branch "$T/acme-api")" = feat/ACME-1 ]
  [ "$(current_branch "$T/acme-web")" = feat/ACME-1 ]
  [ "$(current_branch "$RWS/acme-api")" = main ]
  # el agente trabajó desde el directorio del ticket
  [ "$(cat "$FAKE_HC_DIR/agent.cwd")" = "$T" ]
  # solo acme-api tiene commits → solo esa rama llega a origin
  git --git-dir="$REMOTES/acme-api.git" log feat/ACME-1 --format=%s | grep -q 'agente falso en acme-api'
  ! remote_has_branch acme-web feat/ACME-1
  [ "$(cat "$RELAY_STATE_DIR/jobs/$id/repos")" = acme-api ]
  # lanzamiento: nombre, cwd, labels, entorno y argv del adaptador
  line=$(grep '^acme-1|' "$FAKE_HC_DIR/runs.log")
  [[ $line == "acme-1|$T|"* ]]
  [[ $line == *'"relay.ticket":"ACME-1"'* ]]
  [[ $line == *"env RELAY_TICKET=ACME-1 RELAY_JOB_ID=$id RELAY_NODE=remote RELAY_WORKSPACE=acme RELAY_ROLE=implement claude --dangerously-skip-permissions --session-id "* ]]
  [[ $(cat "$RELAY_STATE_DIR/jobs/$id/session_id") =~ ^[0-9a-f-]{36}$ ]]
  grep -q 'código: acme-api, acme-web' "$FAKE_HC_DIR/agent.log"
  [ -z "$(ls "$RELAY_STATE_DIR/queue/running")" ]
}

@test "proc_reap termina solo los procesos con VAR=valor en el entorno" {
  [[ -r /proc/self/environ ]] || skip "sin /proc (solo el nodo remoto, Linux)"
  source "$RELAY_HOME/lib/common.sh"
  env RELAY_JOB_ID=jx sleep 300 </dev/null >/dev/null 2>&1 3>&- &
  a=$!
  env RELAY_JOB_ID=jy sleep 300 </dev/null >/dev/null 2>&1 3>&- &
  b=$!
  sleep 0.3
  [ "$(proc_reap RELAY_JOB_ID=jx)" = 1 ]
  sleep 0.2
  ! kill -0 "$a" 2>/dev/null
  kill -0 "$b"
  kill "$b"
  [ "$(proc_reap RELAY_JOB_ID=nadie)" = 0 ]
}

@test "al cerrar la terminal del agente, termina lo que dejó corriendo (aunque haga setsid)" {
  [[ -r /proc/self/environ ]] || skip "sin /proc (solo el nodo remoto, Linux)"
  id=$(enqueue_ticket)
  FAKE_AGENT_ORPHAN=1 run "$W" run-slot 1
  [ "$(cat "$RELAY_STATE_DIR/jobs/$id/result")" = finished ]
  p=$(cat "$FAKE_HC_DIR/orphan.pid")
  sleep 0.3
  ! kill -0 "$p" 2>/dev/null
  grep -q "terminé 1 proceso(s) que el agente dejó corriendo" "$RELAY_STATE_DIR/jobs/$id/log"
}

@test "el agente puede tocar varios repos" {
  export FAKE_AGENT_REPOS="acme-api acme-web"
  id=$(enqueue_ticket)
  "$W" run-slot 1
  remote_has_branch acme-api feat/ACME-1
  remote_has_branch acme-web feat/ACME-1
  [ "$(sort "$RELAY_STATE_DIR/jobs/$id/repos" | tr '\n' ' ')" = "acme-api acme-web " ]
}

@test "reusa una rama de código que ya existe en origin" {
  d=$(other_clone acme-web)
  git -C "$d" checkout -q -b feat/ACME-1
  echo previo >"$d/previo.txt"; git -C "$d" add previo.txt; git -C "$d" commit -q -m previo
  git -C "$d" push -q origin feat/ACME-1 2>/dev/null
  enqueue_ticket >/dev/null
  "$W" run-slot 1
  [ -f "$RWS/.worktrees/ACME-1/acme-web/previo.txt" ]
}

@test "migra un worktree del layout anterior (.worktrees/<repo>/<T>)" {
  # simula un job viejo: clone + worktree en el layout anterior
  mkdir -p "$RWS"
  git clone -q "$REMOTES/acme-api.git" "$RWS/acme-api" 2>/dev/null
  git -C "$RWS/acme-api" worktree add -q -b feat/ACME-1 "$RWS/.worktrees/acme-api/ACME-1" origin/main
  id=$(enqueue_ticket)
  "$W" run-slot 1
  [ "$(cat "$RELAY_STATE_DIR/jobs/$id/result")" = finished ]
  [ ! -d "$RWS/.worktrees/acme-api" ]
  [ -d "$RWS/.worktrees/ACME-1/acme-api" ]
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
  grep -q 'diálogo conocido (blocked/permission: trust this folder)' "$RELAY_STATE_DIR/jobs/$id/log"
}

@test "cierra la terminal del agente cuando termina ok" {
  export FAKE_AGENT_MODE=stay
  id=$(enqueue_ticket)
  run "$W" run-slot 1
  [ "$status" -eq 0 ]
  [ "$(cat "$RELAY_STATE_DIR/jobs/$id/result")" = finished ]
  [ ! -f "$FAKE_HC_DIR/terms/acme-1.addr" ]
  grep -Eq '^kill t[0-9]+$' "$FAKE_HC_DIR/calls.log"
  grep -q 'terminal .* cerrada (finished)' "$RELAY_STATE_DIR/jobs/$id/log"
}

@test "deja abierta la terminal si el agente cierra con failed" {
  export FAKE_AGENT_MODE=stay FAKE_AGENT_RESULT=failed
  id=$(enqueue_ticket)
  run "$W" run-slot 1
  [ "$(cat "$RELAY_STATE_DIR/jobs/$id/result")" = failed ]
  [ -f "$FAKE_HC_DIR/terms/acme-1.addr" ]
  [ "$(jq -r '."relay.result"' "$FAKE_HC_DIR/terms/acme-1.labels")" = failed ]
  grep -q 'queda abierta (failed)' "$RELAY_STATE_DIR/jobs/$id/log"
}

@test "si la terminal termina sin relay finish, el job falla" {
  export FAKE_AGENT_MODE=exit
  id=$(enqueue_ticket)
  "$W" run-slot 1
  [ "$(cat "$RELAY_STATE_DIR/jobs/$id/result")" = failed ]
  grep -q 'sin relay finish' "$RELAY_STATE_DIR/jobs/$id/log"
}

@test "falla claro si la rama de docs no está en origin, y el slot sigue con el próximo" {
  (cd "$WS" && "$RELAY" init ACME-9) 2>/dev/null   # sin push
  id1=$(enqueue_ticket ACME-9)
  sleep 1
  id2=$(enqueue_ticket ACME-1)
  "$W" run-slot 1
  [ "$(cat "$RELAY_STATE_DIR/jobs/$id1/result")" = failed ]
  grep -q 'no existe en origin' "$RELAY_STATE_DIR/jobs/$id1/log"
  [ "$(cat "$RELAY_STATE_DIR/jobs/$id2/result")" = finished ]
}

@test "un repo sin clonar y sin URL se saltea con aviso" {
  id=$("$W" enqueue implement TICKET=ACME-1 WORKSPACE=acme BRANCH=feat/ACME-1 \
    DOCS_URL="$REMOTES/acme-docs.git" REPO_URLS="acme-api=$REMOTES/acme-api.git")
  "$W" run-slot 1
  [ "$(cat "$RELAY_STATE_DIR/jobs/$id/result")" = finished ]
  grep -q 'acme-web no está clonado' "$RELAY_STATE_DIR/jobs/$id/log"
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

@test "lee la config nueva de origin aunque el clone remoto esté en otra rama" {
  enqueue_ticket >/dev/null; "$W" run-slot 1
  # la config cambia en origin y el clone remoto está en la rama de otro agente
  sed -i.bak 's|^REPOS=.*|REPOS="acme-api:api"|' "$WS/acme-docs/.relay/project.conf"
  rm "$WS/acme-docs/.relay/project.conf.bak"
  git -C "$WS/acme-docs" checkout -q main
  git -C "$WS/acme-docs" commit -q -am "solo api"
  git -C "$WS/acme-docs" push -q origin main 2>/dev/null
  git -C "$RWS/acme-docs" checkout -q -b rama-de-otro-agente
  (cd "$WS" && "$RELAY" init ACME-2) 2>/dev/null
  git -C "$WS/acme-docs" push -q -u origin feat/ACME-2 2>/dev/null
  id=$(enqueue_ticket ACME-2)
  "$W" run-slot 1
  grep -q 'config del proyecto: acme-docs@origin' "$RELAY_STATE_DIR/jobs/$id/log"
  grep -q 'repos: acme-api)' "$RELAY_STATE_DIR/jobs/$id/log"
  [ "$(current_branch "$RWS/acme-docs")" = rama-de-otro-agente ]
}

@test "no confunde un cierre rápido con una terminal muerta (carrera finish/exit)" {
  # el agente falso cierra apenas arranca; repetimos para cubrir la ventana de la carrera
  for t in ACME-11 ACME-12 ACME-13 ACME-14 ACME-15; do
    (cd "$WS" && "$RELAY" init "$t") 2>/dev/null
    git -C "$WS/acme-docs" push -q -u origin "feat/$t" 2>/dev/null
    git -C "$WS/acme-docs" checkout -q main
    enqueue_ticket "$t" >/dev/null
  done
  "$W" run-slot 1
  [ "$(cat "$RELAY_STATE_DIR"/jobs/*/result | sort | uniq -c | tr -s ' ')" = " 5 finished" ]
}
