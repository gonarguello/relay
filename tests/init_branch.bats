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

@test "branch sin repos pone docs en la rama del ticket; rechaza el repo de docs" {
  "$RELAY" init ACME-80 --no-checkout 2>/dev/null
  [ "$(current_branch "$WS/acme-docs")" = main ]
  run "$RELAY" branch ACME-80
  [ "$status" -eq 0 ]
  [ "$(current_branch "$WS/acme-docs")" = feat/ACME-80 ]
  run "$RELAY" branch ACME-80
  [ "$status" -eq 0 ]
  [[ $output == *"ya está en feat/ACME-80"* ]]
  run "$RELAY" branch ACME-80 docs
  [ "$status" -ne 0 ]
  [[ $output == *"repo de docs"* ]]
}

# --- flujo interactivo (skill relay): spec escrita, sin checkout, adoptar trabajo --------

spec_file() {
  printf -- '---\nvieja: x\n---\n\n# %s — Exportar órdenes\n\n## Contexto\n\nPorque sí.\n\n## Criterios de aceptación\n\n- CA1 — %s\n' \
    "$1" "${2:-exporta CSV}" >"$TEST_ROOT/$1.md"
  printf '%s' "$TEST_ROOT/$1.md"
}

@test "init --spec usa la spec escrita con el frontmatter de relay" {
  run "$RELAY" init ACME-90 --spec "$(spec_file ACME-90)"
  [ "$status" -eq 0 ]
  spec=$WS/acme-docs/tickets/ACME-90/spec.md
  [ "$(head -1 "$spec")" = --- ]
  grep -q '^ticket: ACME-90$' "$spec"
  ! grep -q '^vieja:' "$spec"
  grep -q '^# ACME-90 — Exportar órdenes$' "$spec"
  grep -q '^- CA1 — exporta CSV$' "$spec"
  ! grep -q 'Completar\|La escribe el agente' "$spec"
  [ "$(git -C "$WS/acme-docs" log -1 --format=%s)" = "docs(ACME-90): spec" ]
  # por stdin y sin título: avisa
  git -C "$WS/acme-docs" checkout -q main
  run "$RELAY" init ACME-91 --spec - <<<$'## Contexto\n\nalgo'
  [ "$status" -eq 0 ]
  [[ $output == *"no tiene título"* ]]
  run "$RELAY" init ACME-92 --spec "$TEST_ROOT/no-existe.md"
  [ "$status" -ne 0 ]
  ! git -C "$WS/acme-docs" show-ref --verify --quiet refs/heads/feat/ACME-92
}

@test "init --no-checkout crea la rama con la spec sin tocar el checkout, aunque docs esté sucio" {
  git -C "$WS/acme-docs" checkout -q -b feat/ACME-1
  echo borrador >"$WS/acme-docs/notas.md"
  push_commit_from_other acme-docs main
  run "$RELAY" init ACME-93 --spec "$(spec_file ACME-93)" --no-checkout --push --type fix
  [ "$status" -eq 0 ]
  [ "$(current_branch "$WS/acme-docs")" = feat/ACME-1 ]
  [ -f "$WS/acme-docs/notas.md" ]
  [ ! -e "$WS/acme-docs/tickets/ACME-93" ]
  # parte de origin/main y quedó en origin
  git -C "$WS/acme-docs" merge-base --is-ancestor origin/main fix/ACME-93
  git -C "$WS/acme-docs" show origin/fix/ACME-93:tickets/ACME-93/spec.md | grep -q '^branch: fix/ACME-93$'
  [ -z "$(git -C "$WS/acme-docs" worktree list | grep -v "$WS/acme-docs ")" ]
  # no admite repos ni --adopt
  run "$RELAY" init ACME-94 api --no-checkout
  [ "$status" -ne 0 ]
  run "$RELAY" init ACME-94 --no-checkout --adopt
  [ "$status" -ne 0 ]
}

@test "init --adopt lleva el trabajo en curso a la rama del ticket" {
  echo cambio >>"$WS/acme-api/README.md"
  echo nuevo >"$WS/acme-api/nuevo.txt"
  printf 'x\n' >"$WS/acme-web/web.txt"
  git -C "$WS/acme-web" add web.txt && git -C "$WS/acme-web" commit -q -m "local sin pushear"
  run "$RELAY" init ACME-95 --adopt --spec "$(spec_file ACME-95)"
  [ "$status" -eq 0 ]
  [ "$(current_branch "$WS/acme-docs")" = feat/ACME-95 ]
  [ "$(current_branch "$WS/acme-api")" = feat/ACME-95 ]
  [ "$(current_branch "$WS/acme-web")" = feat/ACME-95 ]
  # los cambios viajan sin commitear; el commit local queda en la rama del ticket
  grep -q cambio "$WS/acme-api/README.md"
  [ -f "$WS/acme-api/nuevo.txt" ]
  [ "$(git -C "$WS/acme-web" log -1 --format=%s)" = "local sin pushear" ]
  # y main vuelve a origin/main
  [ "$(git -C "$WS/acme-web" rev-parse main)" = "$(git -C "$WS/acme-web" rev-parse origin/main)" ]
  [[ $output == *"acme-api: feat/ACME-95 con tu trabajo en curso"* ]]
}

@test "init --adopt no toma trabajo de la rama de otro ticket y no toca nada" {
  git -C "$WS/acme-api" checkout -q -b feat/ACME-7
  echo cambio >>"$WS/acme-api/README.md"
  run "$RELAY" init ACME-96 --adopt
  [ "$status" -ne 0 ]
  [[ $output == *"otro ticket"* ]]
  [ "$(current_branch "$WS/acme-docs")" = main ]
  ! git -C "$WS/acme-docs" show-ref --verify --quiet refs/heads/feat/ACME-96
}

@test "spec muestra y reemplaza la spec, en el checkout o en otra rama, y pushea si ya estaba en origin" {
  "$RELAY" init ACME-97 --spec "$(spec_file ACME-97)" --no-checkout --push 2>/dev/null
  run "$RELAY" spec ACME-97
  [ "$status" -eq 0 ]
  [[ $output == *"- CA1 — exporta CSV"* ]]
  # otra rama en el checkout: commitea aparte y pushea
  run "$RELAY" spec ACME-97 "$(spec_file ACME-97 'exporta CSV y XLSX')"
  [ "$status" -eq 0 ]
  [ "$(current_branch "$WS/acme-docs")" = main ]
  git -C "$WS/acme-docs" fetch -q
  out=$(git -C "$WS/acme-docs" show origin/feat/ACME-97:tickets/ACME-97/spec.md)
  [[ $out == *"CA1 — exporta CSV y XLSX"* ]]
  [[ $out == *"ticket: ACME-97"* ]]
  [ "$(git -C "$WS/acme-docs" log -1 --format=%s feat/ACME-97)" = "docs(ACME-97): actualiza la spec" ]
  # mismo texto: nada que commitear
  run "$RELAY" spec ACME-97 "$TEST_ROOT/ACME-97.md"
  [ "$status" -eq 0 ]
  [[ $output == *"nada que commitear"* ]]
  # en el checkout (rama local, sin origin): commitea ahí y no pushea
  "$RELAY" init ACME-98 2>/dev/null
  run "$RELAY" spec ACME-98 "$(spec_file ACME-98)"
  [ "$status" -eq 0 ]
  grep -q '^# ACME-98 — Exportar órdenes$' "$WS/acme-docs/tickets/ACME-98/spec.md"
  grep -q '^ticket: ACME-98$' "$WS/acme-docs/tickets/ACME-98/spec.md"
  [ -z "$(git -C "$WS/acme-docs" status --porcelain)" ]
  ! git -C "$WS/acme-docs" show-ref --verify --quiet refs/remotes/origin/feat/ACME-98
  # ticket sin rama
  run "$RELAY" spec ACME-99 "$TEST_ROOT/ACME-97.md"
  [ "$status" -ne 0 ]
  [[ $output == *"relay init ACME-99"* ]]
}
