#!/usr/bin/env bats
# relay dispatch (Mac → remoto, con hc falso que ejecuta "remoto" localmente) y relay finish.

load helpers

setup() {
  setup_env
  setup_fakes
  make_workspace
  export RELAY_REMOTE_MACHINE=iris
  export RELAY_NO_DRAIN=1
  touch "$FAKE_HC_DIR/app-up"
  cd "$WS"
}

job_file() { ls "$RELAY_STATE_DIR"/queue/pending/*.job | head -1; }

@test "dispatch pushea las ramas, crea el space y encola el job" {
  "$RELAY" init ACME-5 api 2>/dev/null
  run "$RELAY" dispatch ACME-5 api
  [ "$status" -eq 0 ]
  [[ ${lines[-1]} =~ ^j[0-9]{8}T ]]
  git --git-dir="$REMOTES/acme-docs.git" rev-parse --verify -q feat/ACME-5 >/dev/null
  git --git-dir="$REMOTES/acme-api.git" rev-parse --verify -q feat/ACME-5 >/dev/null
  f=$(job_file)
  grep -q '^REPO="acme-api"$' "$f"
  grep -q '^AGENT="claude"$' "$f"
  grep -q '^BRANCH="feat/ACME-5"$' "$f"
  grep -q "^DOCS_URL=\"$REMOTES/acme-docs.git\"$" "$f"
  grep -q 'space.new --name relay-acme --machine iris' "$FAKE_HC_DIR/app.log"
  [ "$(cat "$RELAY_STATE_DIR/spaces/acme")" = spFAKE1 ]
}

@test "dispatch reutiliza un space existente" {
  echo '{"spaces":[{"id":"iris/spOLD","name":"relay-acme","machine":"iris"}]}' >"$FAKE_HC_DIR/app-spaces.json"
  "$RELAY" init ACME-5 api 2>/dev/null
  "$RELAY" dispatch ACME-5 api codex 2>/dev/null
  ! grep -q space.new "$FAKE_HC_DIR/app.log"
  [ "$(cat "$RELAY_STATE_DIR/spaces/acme")" = spOLD ]
  grep -q '^AGENT="codex"$' "$(job_file)"
}

@test "dispatch encola igual con herdr-app cerrado" {
  rm "$FAKE_HC_DIR/app-up"
  "$RELAY" init ACME-5 api 2>/dev/null
  run "$RELAY" dispatch ACME-5 api
  [ "$status" -eq 0 ]
  [[ $output == *"herdr-app no está abierto"* ]]
  [ -n "$(job_file)" ]
}

@test "dispatch rechaza cambios sin commitear, ramas faltantes y agentes no válidos" {
  "$RELAY" init ACME-5 api 2>/dev/null
  echo x >>"$WS/acme-api/README.md"
  run "$RELAY" dispatch ACME-5 api
  [[ $output == *"cambios sin commitear"* ]]
  git -C "$WS/acme-api" checkout -q -- README.md
  run "$RELAY" dispatch ACME-5 web
  [[ $output == *"relay branch ACME-5 web"* ]]
  run "$RELAY" dispatch ACME-5 api gemini
  [[ $output == *"agente desconocido"* ]]
  [ ! -d "$RELAY_STATE_DIR/queue/pending" ] || [ -z "$(ls "$RELAY_STATE_DIR/queue/pending")" ]
}

@test "dispatch exige REMOTE_MACHINE" {
  unset RELAY_REMOTE_MACHINE
  "$RELAY" init ACME-5 api 2>/dev/null
  run "$RELAY" dispatch ACME-5 api
  [[ $output == *"configurá REMOTE_MACHINE"* ]]
}

@test "finish ok valida, commitea restos y pushea código y docs" {
  "$RELAY" init ACME-6 api 2>/dev/null
  echo código >"$WS/acme-api/nuevo.txt"
  echo nota >"$WS/acme-docs/tickets/ACME-6/notas.md"
  cd "$WS/acme-api"
  RELAY_VALIDATE_STANDARD=true RELAY_JOB_ID=j20261218T000000Z-abcd run "$RELAY" finish ok "listo"
  [ "$status" -eq 0 ]
  [[ $output == *"validación ok"* ]]
  git --git-dir="$REMOTES/acme-api.git" log feat/ACME-6 --format=%s | grep -q 'cambios pendientes'
  git --git-dir="$REMOTES/acme-docs.git" show feat/ACME-6:tickets/ACME-6/notas.md | grep -q nota
  [ "$(cat "$RELAY_STATE_DIR/jobs/j20261218T000000Z-abcd/status")" = finished ]
  [ "$(cat "$RELAY_STATE_DIR/jobs/j20261218T000000Z-abcd/summary")" = listo ]
}

@test "finish ok con validación fallida no commitea ni pushea" {
  "$RELAY" init ACME-7 api 2>/dev/null
  echo x >"$WS/acme-api/nuevo.txt"
  cd "$WS/acme-api"
  RELAY_VALIDATE_STANDARD='echo rompe >&2; exit 3' run "$RELAY" finish ok
  [ "$status" -ne 0 ]
  [[ $output == *"la validación falló"* ]]
  [ -n "$(git status --porcelain)" ]
  ! git --git-dir="$REMOTES/acme-api.git" rev-parse --verify -q feat/ACME-7 >/dev/null
}

@test "finish parked no valida; finish fuera de la rama del ticket falla" {
  "$RELAY" init ACME-8 api 2>/dev/null
  cd "$WS/acme-api"
  RELAY_VALIDATE_STANDARD=false run "$RELAY" finish parked
  [ "$status" -eq 0 ]
  cd "$WS/acme-web"
  run "$RELAY" finish ok
  [ "$status" -ne 0 ]
}
