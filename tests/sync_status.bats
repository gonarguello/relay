#!/usr/bin/env bats
# relay sync / relay status

load helpers

setup() {
  setup_env
  make_workspace
  cd "$WS"
}

@test "sync actualiza main por fast-forward cuando estás parado en main" {
  push_commit_from_other acme-api main
  run "$RELAY" sync
  [ "$status" -eq 0 ]
  [[ $output == *"acme-api: main actualizada"* ]]
  [ "$(git -C "$WS/acme-api" rev-parse HEAD)" = "$(git -C "$WS/acme-api" rev-parse origin/main)" ]
}

@test "sync actualiza main sin checkout cuando estás en otra rama" {
  "$RELAY" init ACME-1 api 2>/dev/null
  push_commit_from_other acme-api main
  run "$RELAY" sync
  [ "$status" -eq 0 ]
  [ "$(current_branch "$WS/acme-api")" = feat/ACME-1 ]
  [ "$(git -C "$WS/acme-api" rev-parse main)" = "$(git -C "$WS/acme-api" rev-parse origin/main)" ]
}

@test "sync no toca main con cambios sin commitear ni si divergió" {
  push_commit_from_other acme-web main
  echo sucio >>"$WS/acme-web/README.md"
  run "$RELAY" sync
  [[ $output == *"acme-web: en main con cambios sin commitear"* ]]
  git -C "$WS/acme-web" checkout -q -- README.md
  echo local >"$WS/acme-web/l.txt"
  git -C "$WS/acme-web" add l.txt
  git -C "$WS/acme-web" commit -q -m local
  run "$RELAY" sync
  [[ $output == *"acme-web: main divergió"* ]]
}

@test "sync lista ramas de tickets activas en origin" {
  "$RELAY" init ACME-2 api 2>/dev/null
  git -C "$WS/acme-api" push -q -u origin feat/ACME-2 2>/dev/null
  git -C "$WS/acme-docs" push -q -u origin feat/ACME-2 2>/dev/null
  d=$(other_clone acme-web)
  git -C "$d" checkout -q -b feature/no-ticket
  git -C "$d" push -q origin feature/no-ticket 2>/dev/null
  run "$RELAY" sync
  [ "$status" -eq 0 ]
  [[ $output == *"acme-api   feat/ACME-2"* ]]
  [[ $output == *"acme-docs  feat/ACME-2"* ]]
  [[ $output != *"no-ticket"* ]]
}

@test "sync borra worktrees mergeados y conserva los activos, con cambios o con job en curso" {
  local api=$WS/acme-api wt=$WS/.worktrees
  # mergeado: rama con commit, pusheada, mergeada a main y borrada en origin
  git -C "$api" worktree add -q -b feat/ACME-3 "$wt/ACME-3/acme-api" main
  echo f >"$wt/ACME-3/acme-api/f.txt"
  git -C "$wt/ACME-3/acme-api" add f.txt
  git -C "$wt/ACME-3/acme-api" commit -q -m f
  git -C "$wt/ACME-3/acme-api" push -q -u origin feat/ACME-3 2>/dev/null
  git -C "$api" merge -q --ff-only feat/ACME-3
  git -C "$api" push -q origin main 2>/dev/null
  git -C "$api" push -q origin --delete feat/ACME-3 2>/dev/null
  # activo: rama en origin
  git -C "$api" worktree add -q -b feat/ACME-4 "$wt/ACME-4/acme-api" main
  git -C "$wt/ACME-4/acme-api" push -q -u origin feat/ACME-4 2>/dev/null
  # sin commits ni remoto (repo que el agente no tocó) pero con cambios locales
  git -C "$api" worktree add -q -b feat/ACME-5 "$wt/ACME-5/acme-api" main
  echo wip >"$wt/ACME-5/acme-api/wip.txt"
  # sin commits ni remoto, pero con un job corriendo para ese ticket
  git -C "$api" worktree add -q -b feat/ACME-6 "$wt/ACME-6/acme-api" main
  mkdir -p "$RELAY_STATE_DIR/queue/running"
  printf 'JOB_ID="j1"\nTICKET="ACME-6"\n' >"$RELAY_STATE_DIR/queue/running/j1.job"
  run "$RELAY" sync
  [ "$status" -eq 0 ]
  [ ! -d "$wt/ACME-3" ]
  [[ $output == *"worktree feat/ACME-3 eliminado"* ]]
  [ -d "$wt/ACME-4/acme-api" ]
  [ -d "$wt/ACME-5/acme-api" ]
  [[ $output == *"feat/ACME-5 está mergeado pero tiene cambios"* ]]
  [ -d "$wt/ACME-6/acme-api" ]
}

@test "status muestra repos y tickets con estado derivado" {
  "$RELAY" init ACME-7 2>/dev/null                 # draft
  git -C "$WS/acme-docs" checkout -q main
  "$RELAY" init ACME-8 api 2>/dev/null             # ready
  git -C "$WS/acme-docs" checkout -q main
  "$RELAY" init ACME-9 web 2>/dev/null             # parked
  echo "¿Qué moneda?" >"$WS/acme-docs/tickets/ACME-9/question.md"
  git -C "$WS/acme-docs" add tickets
  git -C "$WS/acme-docs" commit -q -m q
  echo cambio >>"$WS/acme-web/README.md"
  run "$RELAY" status
  [ "$status" -eq 0 ]
  [[ $output == *"acme-web   feat/ACME-9  modificado"* ]]
  [[ $output =~ ACME-7\ +draft ]]
  [[ $output =~ ACME-8\ +ready\ +feat/ACME-8\ +api ]]
  [[ $output =~ ACME-9\ +parked ]]
}

@test "status: answer.md posterior saca el ticket de parked" {
  "$RELAY" init ACME-10 api 2>/dev/null
  echo q >"$WS/acme-docs/tickets/ACME-10/question.md"
  git -C "$WS/acme-docs" add tickets
  GIT_COMMITTER_DATE='2026-01-01T10:00:00' git -C "$WS/acme-docs" commit -q -m q
  echo a >"$WS/acme-docs/tickets/ACME-10/answer.md"
  git -C "$WS/acme-docs" add tickets
  GIT_COMMITTER_DATE='2026-01-01T11:00:00' git -C "$WS/acme-docs" commit -q -m a
  run "$RELAY" status
  [[ $output =~ ACME-10\ +ready ]]
}

@test "status sin tickets lo dice" {
  run "$RELAY" status
  [ "$status" -eq 0 ]
  [[ $output == *"no hay tickets"* ]]
}
