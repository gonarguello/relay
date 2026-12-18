#!/usr/bin/env bats
# relay dispatch (local → remoto, con hc falso que ejecuta el "remoto" localmente) y relay finish.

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

@test "dispatch sin repo: pushea docs, manda las URLs de todos los repos y encola" {
  "$RELAY" init ACME-5 2>/dev/null
  run "$RELAY" dispatch ACME-5
  [ "$status" -eq 0 ]
  [[ ${lines[-1]} =~ ^j[0-9]{8}T ]]
  [[ $output != *"remote:"* ]]
  remote_has_branch acme-docs feat/ACME-5
  ! remote_has_branch acme-api feat/ACME-5
  f=$(job_file)
  grep -q '^AGENT="claude"$' "$f"
  grep -q '^BRANCH="feat/ACME-5"$' "$f"
  grep -q "^DOCS_URL=\"$REMOTES/acme-docs.git\"$" "$f"
  grep -q "^REPO_URLS=\"acme-api=$REMOTES/acme-api.git,acme-web=$REMOTES/acme-web.git\"$" "$f"
  grep -q 'space.new --name relay-acme --machine iris' "$FAKE_HC_DIR/app.log"
  [ "$(cat "$RELAY_STATE_DIR/spaces/acme")" = spFAKE1 ]
}

@test "dispatch pushea las ramas de código que ya existan localmente" {
  "$RELAY" init ACME-5 web 2>/dev/null
  echo previo >"$WS/acme-web/previo.txt"
  git -C "$WS/acme-web" add previo.txt
  git -C "$WS/acme-web" commit -q -m previo
  run "$RELAY" dispatch ACME-5 codex
  [ "$status" -eq 0 ]
  remote_has_branch acme-web feat/ACME-5
  ! remote_has_branch acme-api feat/ACME-5
  grep -q '^AGENT="codex"$' "$(job_file)"
}

@test "dispatch no pushea ramas atrasadas y frena si divergieron" {
  "$RELAY" init ACME-5 web 2>/dev/null
  git -C "$WS/acme-web" push -q -u origin feat/ACME-5 2>/dev/null
  d=$(other_clone acme-web)
  git -C "$d" fetch -q origin && git -C "$d" checkout -q -b feat/ACME-5 origin/feat/ACME-5
  echo r >"$d/r.txt"; git -C "$d" add r.txt; git -C "$d" commit -q -m remoto; git -C "$d" push -q origin feat/ACME-5 2>/dev/null
  run "$RELAY" dispatch ACME-5
  [ "$status" -eq 0 ]
  [[ $output == *"acme-web: origin/feat/ACME-5 tiene commits que no están acá"* ]]
  echo l >"$WS/acme-web/l.txt"; git -C "$WS/acme-web" add l.txt; git -C "$WS/acme-web" commit -q -m local
  run "$RELAY" dispatch ACME-5
  [ "$status" -ne 0 ]
  [[ $output == *"divergieron"* ]]
}

@test "dispatch reutiliza un space existente y encola igual con herdr-app cerrado" {
  echo '{"spaces":[{"id":"iris/spOLD","name":"relay-acme","machine":"iris"}]}' >"$FAKE_HC_DIR/app-spaces.json"
  "$RELAY" init ACME-5 2>/dev/null
  "$RELAY" dispatch ACME-5 2>/dev/null
  ! grep -q space.new "$FAKE_HC_DIR/app.log"
  [ "$(cat "$RELAY_STATE_DIR/spaces/acme")" = spOLD ]
  rm "$FAKE_HC_DIR/app-up"
  run "$RELAY" dispatch ACME-5
  [ "$status" -eq 0 ]
  [[ $output == *"herdr-app no está abierto"* ]]
}

@test "dispatch rechaza: sin spec, cambios sin commitear, agente inválido, sin REMOTE_MACHINE" {
  run "$RELAY" dispatch ACME-5
  [[ $output == *"relay init ACME-5"* ]]
  "$RELAY" init ACME-5 api 2>/dev/null
  echo x >>"$WS/acme-api/README.md"
  run "$RELAY" dispatch ACME-5
  [[ $output == *"acme-api tiene cambios sin commitear"* ]]
  git -C "$WS/acme-api" checkout -q -- README.md
  run "$RELAY" dispatch ACME-5 gemini
  [[ $output == *"agente desconocido"* ]]
  RELAY_REMOTE_MACHINE='' run "$RELAY" dispatch ACME-5
  [[ $output == *"configurá REMOTE_MACHINE"* ]]
  [ ! -d "$RELAY_STATE_DIR/queue/pending" ] || [ -z "$(ls "$RELAY_STATE_DIR/queue/pending")" ]
}

# --- finish (modo local: repos del workspace parados en la rama del ticket) ---------------

@test "finish ok valida y pushea solo los repos tocados, y los docs" {
  "$RELAY" init ACME-6 api web 2>/dev/null
  echo código >"$WS/acme-api/nuevo.txt"                      # tocado: sin commitear
  echo nota >"$WS/acme-docs/tickets/ACME-6/notas.md"
  RELAY_VALIDATE_STANDARD=true RELAY_JOB_ID=j20261218T000000Z-abcd run "$RELAY" finish ok "listo"
  [ "$status" -eq 0 ]
  [[ $output == *"acme-api: validación ok"* ]]
  [[ $output == *"repos: acme-api"* ]]
  git --git-dir="$REMOTES/acme-api.git" log feat/ACME-6 --format=%s | grep -q 'cambios pendientes'
  ! remote_has_branch acme-web feat/ACME-6                     # en la rama pero sin cambios
  git --git-dir="$REMOTES/acme-docs.git" show feat/ACME-6:tickets/ACME-6/notas.md | grep -q nota
  [ "$(cat "$RELAY_STATE_DIR/jobs/j20261218T000000Z-abcd/status")" = finished ]
  [ "$(cat "$RELAY_STATE_DIR/jobs/j20261218T000000Z-abcd/repos")" = acme-api ]
}

@test "finish usa la validación por repo (VALIDATE_<NIVEL>_<alias>) antes que la general" {
  "$RELAY" init ACME-7 api web 2>/dev/null
  echo a >"$WS/acme-api/a.txt"
  echo w >"$WS/acme-web/w.txt"
  printf '%s\n' "VALIDATE_STANDARD_web='echo web-falla >&2; exit 3'" >>"$WS/acme-docs/.relay/project.conf"
  RELAY_VALIDATE_STANDARD=true run "$RELAY" finish ok
  [ "$status" -ne 0 ]
  [[ $output == *"acme-web: la validación falló"* ]]
  # nada se commiteó ni pusheó en ningún repo
  [ -n "$(git -C "$WS/acme-api" status --porcelain)" ]
  ! remote_has_branch acme-api feat/ACME-7
}

@test "finish parked no valida; un push rechazado se reporta como error" {
  "$RELAY" init ACME-8 api 2>/dev/null
  echo x >"$WS/acme-api/x.txt"
  RELAY_VALIDATE_STANDARD=false run "$RELAY" finish parked
  [ "$status" -eq 0 ]
  # otro empuja a la misma rama → el próximo push local es rechazado (no fast-forward)
  d=$(other_clone acme-api)
  git -C "$d" fetch -q origin && git -C "$d" checkout -q -b feat/ACME-8 origin/feat/ACME-8
  echo o >"$d/o.txt"; git -C "$d" add o.txt; git -C "$d" commit -q -m otro; git -C "$d" push -q origin feat/ACME-8 2>/dev/null
  echo y >"$WS/acme-api/y.txt"
  run "$RELAY" finish parked
  [ "$status" -ne 0 ]
  [[ $output == *"acme-api: no pude pushear"* ]]
}

@test "finish desde el directorio del ticket (layout remoto) detecta el ticket por la carpeta" {
  mkdir -p "$WS/.worktrees/ACME-9"
  git -C "$WS/acme-docs" worktree add -q -b feat/ACME-9 "$WS/.worktrees/ACME-9/acme-docs" main
  mkdir -p "$WS/.worktrees/ACME-9/acme-docs/tickets/ACME-9"
  echo spec >"$WS/.worktrees/ACME-9/acme-docs/tickets/ACME-9/spec.md"
  git -C "$WS/acme-api" worktree add -q -b feat/ACME-9 "$WS/.worktrees/ACME-9/acme-api" main
  echo z >"$WS/.worktrees/ACME-9/acme-api/z.txt"
  cd "$WS/.worktrees/ACME-9"
  run "$RELAY" finish parked
  [ "$status" -eq 0 ]
  remote_has_branch acme-api feat/ACME-9
  git --git-dir="$REMOTES/acme-docs.git" show feat/ACME-9:tickets/ACME-9/spec.md | grep -q spec
}
