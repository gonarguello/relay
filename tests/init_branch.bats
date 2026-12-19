#!/usr/bin/env bats
# relay init / relay branch

load helpers

setup() {
  setup_env
  make_workspace
  cd "$WS"
}

@test "init crea rama y spec en docs, y ramas en los repos pedidos" {
  run "$RELAY" init ACME-12 api
  [ "$status" -eq 0 ]
  [ "$(current_branch "$WS/acme-docs")" = feat/ACME-12 ]
  [ "$(current_branch "$WS/acme-api")" = feat/ACME-12 ]
  [ "$(current_branch "$WS/acme-web")" = main ]
  spec=$WS/acme-docs/tickets/ACME-12/spec.md
  [ -f "$spec" ]
  grep -q '^ticket: ACME-12$' "$spec"
  grep -q '^branch: feat/ACME-12$' "$spec"
  grep -q '^tracker_url: https://acme.example/browse/ACME-12?a=1&b=2$' "$spec"
  grep -q '^- acme-api$' "$spec"
  # commiteada, árbol limpio
  [ -z "$(git -C "$WS/acme-docs" status --porcelain)" ]
  [ "$(git -C "$WS/acme-docs" log -1 --format=%s)" = "docs(ACME-12): spec inicial" ]
}

@test "init reusa la spec de un ticket de seguimiento que ya está en la base" {
  mkdir -p "$WS/acme-docs/tickets/ACME-30"
  printf '# ACME-30 — seguimiento\n' >"$WS/acme-docs/tickets/ACME-30/spec.md"
  git -C "$WS/acme-docs" add tickets && git -C "$WS/acme-docs" commit -q -m "docs: followup ACME-30"
  git -C "$WS/acme-docs" push -q origin main 2>/dev/null
  run "$RELAY" init ACME-30 api
  [ "$status" -eq 0 ]
  [[ $output == *"con la spec que ya estaba en main"* ]]
  [ "$(current_branch "$WS/acme-docs")" = feat/ACME-30 ]
  [ "$(current_branch "$WS/acme-api")" = feat/ACME-30 ]
  [ "$(cat "$WS/acme-docs/tickets/ACME-30/spec.md")" = "# ACME-30 — seguimiento" ]
  # una carpeta sin spec sigue siendo un error
  git -C "$WS/acme-docs" checkout -q main
  mkdir -p "$WS/acme-docs/tickets/ACME-31" && touch "$WS/acme-docs/tickets/ACME-31/notas.md"
  git -C "$WS/acme-docs" add tickets && git -C "$WS/acme-docs" commit -q -m "docs: ACME-31"
  run "$RELAY" init ACME-31
  [ "$status" -ne 0 ]
  [[ $output == *"sin spec.md"* ]]
}

@test "init respeta --type y valida contra BRANCH_TYPES" {
  run "$RELAY" init ACME-13 --type fix
  [ "$status" -eq 0 ]
  [ "$(current_branch "$WS/acme-docs")" = fix/ACME-13 ]
  git -C "$WS/acme-docs" checkout -q main
  run "$RELAY" init ACME-14 --type chore
  [ "$status" -ne 0 ]
  [[ $output == *"tipo de rama 'chore' inválido"* ]]
}

@test "init rechaza tickets mal formados" {
  run "$RELAY" init acme-1
  [ "$status" -ne 0 ]
  [[ $output == *"ticket inválido"* ]]
}

@test "init no modifica nada si un repo tiene cambios sin commitear" {
  echo sucio >>"$WS/acme-web/README.md"
  run "$RELAY" init ACME-20 api web
  [ "$status" -ne 0 ]
  [[ $output == *"acme-web tiene cambios sin commitear"* ]]
  [ "$(current_branch "$WS/acme-docs")" = main ]
  [ "$(current_branch "$WS/acme-api")" = main ]
  ! git -C "$WS/acme-docs" show-ref --verify --quiet refs/heads/feat/ACME-20
}

@test "init falla si el ticket ya tiene rama (local o en origin)" {
  "$RELAY" init ACME-30 2>/dev/null
  git -C "$WS/acme-docs" checkout -q main
  run "$RELAY" init ACME-30
  [ "$status" -ne 0 ]
  [[ $output == *"ya tiene la rama feat/ACME-30"* ]]
  # rama creada por otro en origin
  d=$(other_clone acme-docs)
  git -C "$d" checkout -q -b fix/ACME-31
  git -C "$d" push -q origin fix/ACME-31 2>/dev/null
  run "$RELAY" init ACME-31
  [ "$status" -ne 0 ]
  [[ $output == *"fix/ACME-31"* ]]
}

@test "init parte de la base actualizada" {
  push_commit_from_other acme-docs main
  run "$RELAY" init ACME-40
  [ "$status" -eq 0 ]
  git -C "$WS/acme-docs" merge-base --is-ancestor origin/main HEAD
}

@test "branch usa el tipo de la rama de docs" {
  "$RELAY" init ACME-50 --type fix 2>/dev/null
  run "$RELAY" branch ACME-50 web
  [ "$status" -eq 0 ]
  [ "$(current_branch "$WS/acme-web")" = fix/ACME-50 ]
}

@test "branch trae la rama de origin si ya existe" {
  "$RELAY" init ACME-60 2>/dev/null
  git -C "$WS/acme-docs" push -q -u origin feat/ACME-60 2>/dev/null
  d=$(other_clone acme-api)
  git -C "$d" checkout -q -b feat/ACME-60
  echo trabajo >"$d/work.txt"
  git -C "$d" add work.txt
  git -C "$d" commit -q -m work
  git -C "$d" push -q origin feat/ACME-60 2>/dev/null
  run "$RELAY" branch ACME-60 api
  [ "$status" -eq 0 ]
  [[ $output == *"traída de origin"* ]]
  [ -f "$WS/acme-api/work.txt" ]
  [ "$(git -C "$WS/acme-api" rev-parse --abbrev-ref '@{upstream}')" = origin/feat/ACME-60 ]
}

@test "branch falla si el ticket no tiene rama en docs" {
  run "$RELAY" branch ACME-70 api
  [ "$status" -ne 0 ]
  [[ $output == *"relay init ACME-70"* ]]
}

@test "branch exige al menos un repo y rechaza el repo de docs" {
  "$RELAY" init ACME-80 2>/dev/null
  run "$RELAY" branch ACME-80
  [ "$status" -eq 2 ]
  run "$RELAY" branch ACME-80 docs
  [ "$status" -ne 0 ]
  [[ $output == *"repo de docs"* ]]
}
