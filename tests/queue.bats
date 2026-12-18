#!/usr/bin/env bats
# Cola de jobs: validación, orden, exclusión por ticket y cancelación.

load helpers

setup() {
  setup_env
  setup_fakes
  export RELAY_NO_DRAIN=1
  W="$RELAY_HOME/bin/relay-worker"
}

pending() { ls "$RELAY_STATE_DIR/queue/pending" | wc -l | tr -d ' '; }

@test "enqueue valida tipo, claves y valores" {
  run "$W" enqueue nope TICKET=ACME-1 WORKSPACE=acme
  [[ $output == *"tipo de job inválido"* ]]
  run "$W" enqueue implement TICKET=ACME-1 WORKSPACE=acme FOO=1
  [[ $output == *"clave de job desconocida: FOO"* ]]
  run "$W" enqueue implement TICKET=ACME-1 WORKSPACE=acme 'AGENT=a;rm -rf /'
  [[ $output == *"valor inválido para AGENT"* ]]
  run "$W" enqueue implement TICKET=ACME-1 WORKSPACE=acme REPO=acme-api
  [[ $output == *"clave de job desconocida: REPO"* ]]
  run "$W" enqueue implement TICKET=ACME-1 WORKSPACE=acme 'BRANCH=a b'
  [[ $output == *"valor inválido para BRANCH"* ]]
  run "$W" enqueue implement TICKET=bad WORKSPACE=acme
  [[ $output == *"ticket inválido"* ]]
  run "$W" enqueue implement TICKET=ACME-1 WORKSPACE=acme JOB_ID=x
  [[ $output == *"la asigna relay"* ]]
  [ "$(pending)" = 0 ]
}

@test "enqueue escribe el job y lo deja pendiente" {
  run "$W" enqueue implement TICKET=ACME-1 WORKSPACE=acme BRANCH=feat/ACME-1 \
    DOCS_URL=git@github.com:o/acme-docs.git AGENT=claude \
    REPO_URLS=acme-api=git@github.com:o/acme-api.git,acme-web=https://github.com/o/acme-web
  [ "$status" -eq 0 ]
  [[ $output =~ ^j[0-9]{8}T[0-9]{6}Z-[0-9a-f]{4}$ ]]
  f=$(ls "$RELAY_STATE_DIR"/queue/pending/*.job)
  grep -q '^TICKET="ACME-1"$' "$f"
  grep -q '^DOCS_URL="git@github.com:o/acme-docs.git"$' "$f"
  grep -q '^TYPE="implement"$' "$f"
  grep -q '^REPO_URLS="acme-api=git@github.com:o/acme-api.git,acme-web=https://github.com/o/acme-web"$' "$f"
}

@test "claim respeta el orden y no toma dos jobs del mismo ticket" {
  "$W" enqueue implement TICKET=ACME-1 WORKSPACE=acme >/dev/null; sleep 1
  "$W" enqueue implement TICKET=ACME-1 WORKSPACE=acme >/dev/null; sleep 1
  "$W" enqueue implement TICKET=ACME-2 WORKSPACE=acme >/dev/null
  first=$("$W" claim)
  grep -q 'TICKET="ACME-1"' "$first"
  second=$("$W" claim)
  grep -q 'TICKET="ACME-2"' "$second"
  run "$W" claim
  [ "$status" -ne 0 ]
  [ "$(pending)" = 1 ]
}

@test "list muestra jobs y cancel saca un pendiente" {
  id=$("$W" enqueue implement TICKET=ACME-3 WORKSPACE=acme BRANCH=feat/ACME-3)
  run "$W" list
  [[ $output == *"pending"*"$id"*"ACME-3"*"feat/ACME-3"* ]]
  run "$W" cancel "$id"
  [ "$status" -eq 0 ]
  [ "$(pending)" = 0 ]
  [ "$(cat "$RELAY_STATE_DIR/jobs/$id/result")" = cancelled ]
  run "$W" cancel 'j1; rm'
  [ "$status" -ne 0 ]
}

@test "drain lanza un runner por slot libre como terminal hc" {
  unset RELAY_NO_DRAIN
  export RELAY_MAX_WORKERS=2
  "$W" drain
  grep -q '^relay-slot-1|' "$FAKE_HC_DIR/runs.log"
  grep -q '^relay-slot-2|' "$FAKE_HC_DIR/runs.log"
  grep -q 'run-slot 1$' "$FAKE_HC_DIR/runs.log"
}
