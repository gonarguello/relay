#!/usr/bin/env bats
# Descubrimiento del workspace, repos y setup.

load helpers

setup() {
  setup_env
  make_workspace
}

ws_eval() { # corre código con las libs cargadas, desde el cwd actual
  bash -c 'source "$RELAY_HOME/lib/common.sh"; source "$RELAY_HOME/lib/config.sh"
           source "$RELAY_HOME/lib/workspace.sh"; source "$RELAY_HOME/lib/git.sh"; '"$1"
}

@test "encuentra la raíz desde un subdirectorio de un repo de código" {
  mkdir -p "$WS/acme-api/src/deep"
  cd "$WS/acme-api/src/deep"
  run ws_eval 'ws_load; echo "$WS_ROOT|$WS_DOCS_NAME|${WS_REPOS[*]}"'
  [ "$status" -eq 0 ]
  [ "$output" = "$(cd "$WS" && pwd -P)|acme-docs|acme-api acme-web" ]
}

@test "encuentra la raíz desde el repo de docs" {
  cd "$WS/acme-docs"
  run ws_eval 'ws_load; echo "$WS_NAME"'
  [ "$output" = acme ]
}

@test "falla fuera de un workspace con una sugerencia" {
  mkdir -p "$TEST_ROOT/fuera"
  cd "$TEST_ROOT/fuera"
  run ws_eval 'ws_load'
  [ "$status" -ne 0 ]
  [[ $output == *"relay setup"* ]]
}

@test "resuelve alias, nombre y docs; rechaza desconocidos" {
  cd "$WS"
  run ws_eval 'ws_load; ws_resolve_repo api; echo; ws_resolve_repo acme-web; echo; ws_resolve_repo docs'
  [ "${lines[0]}" = acme-api ]
  [ "${lines[1]}" = acme-web ]
  [ "${lines[2]}" = acme-docs ]
  run ws_eval 'ws_load; ws_resolve_repo nope'
  [ "$status" -ne 0 ]
  [[ $output == *"repo desconocido 'nope'"* ]]
  [[ $output == *"api(acme-api)"* ]]
}

@test "rechaza REPOS con alias duplicado" {
  printf 'REPOS="acme-api:x acme-web:x"\n' >"$WS/acme-docs/.relay/project.conf"
  cd "$WS"
  run ws_eval 'ws_load'
  [ "$status" -ne 0 ]
  [[ $output == *"alias duplicado"* ]]
}

@test "setup detecta docs y repos hermanos y no pisa sin --force" {
  rm -rf "$WS/acme-docs/.relay"
  git -C "$WS/acme-docs" checkout -q -b task/OTRA-1   # la base no es la rama actual
  mkdir -p "$WS/notarepo" "$WS/.worktrees"
  cd "$WS"
  run "$RELAY" setup
  [ "$status" -eq 0 ]
  grep -q '^PROJECT=acme$' "$WS/acme-docs/.relay/project.conf"
  grep -q '^REPOS="acme-api:api acme-web:web"$' "$WS/acme-docs/.relay/project.conf"
  grep -q '^BASE_BRANCH=main$' "$WS/acme-docs/.relay/project.conf"
  [ -f "$WS/acme-docs/.relay/team.conf" ]
  run "$RELAY" setup
  [ "$status" -ne 0 ]
  [[ $output == *"--force"* ]]
  run "$RELAY" setup --force
  [ "$status" -eq 0 ]
}

@test "el CLI muestra ayuda, versión y rechaza comandos desconocidos" {
  run "$RELAY" --help
  [ "$status" -eq 0 ]
  [[ $output == *"init <TICKET>"* ]]
  run "$RELAY" --version
  [[ $output == "relay "* ]]
  run "$RELAY" nope
  [ "$status" -ne 0 ]
  [[ $output == *"comando desconocido"* ]]
  run "$RELAY" '../etc'
  [ "$status" -ne 0 ]
}

@test "lee la config de origin si el checkout de docs está en una rama sin .relay" {
  git -C "$WS/acme-docs" checkout -q --orphan otra
  git -C "$WS/acme-docs" rm -rqf .
  echo x >"$WS/acme-docs/x.txt"
  git -C "$WS/acme-docs" add x.txt
  git -C "$WS/acme-docs" commit -q -m otra
  [ ! -f "$WS/acme-docs/.relay/project.conf" ]
  cd "$WS/acme-api"
  run ws_eval 'ws_load; echo "$WS_CONF_SOURCE|${WS_REPOS[*]}|$(team_handle juan)"'
  [ "$status" -eq 0 ]
  # origin/HEAD no existe al clonar un bare vacío: cae a origin/main
  [[ $output =~ ^acme-docs@origin/(HEAD|main)\|acme-api\ acme-web\|juanperez-gh$ ]]
  [ "$(current_branch "$WS/acme-docs")" = otra ]
}
