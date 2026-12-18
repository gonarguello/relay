#!/usr/bin/env bats
# Parser de configuración: formato, seguridad (no ejecuta nada) y precedencia.

load helpers

setup() {
  setup_env
  source "$RELAY_HOME/lib/common.sh"
  source "$RELAY_HOME/lib/config.sh"
}

@test "parsea comillas dobles, simples, sin comillas y comentarios" {
  cat >"$TEST_ROOT/c.conf" <<'EOF'
# comentario
A="hola mundo"   # coment
B='con # adentro'
C=valor sin comillas   # coment
D=url#fragmento
E=
  F=indentado
EOF
  config_defaults
  config_parse_file "$TEST_ROOT/c.conf"
  [ "$(cfg A)" = "hola mundo" ]
  [ "$(cfg B)" = "con # adentro" ]
  [ "$(cfg C)" = "valor sin comillas" ]
  [ "$(cfg D)" = "url#fragmento" ]
  [ "$(cfg E)" = "" ]
  [ "$(cfg F)" = "indentado" ]
}

@test "nunca ejecuta el contenido de los valores" {
  cat >"$TEST_ROOT/c.conf" <<EOF
X=\$(touch $TEST_ROOT/pwned)
Y=\`touch $TEST_ROOT/pwned2\`
Z="\$HOME"
EOF
  config_defaults
  config_parse_file "$TEST_ROOT/c.conf"
  [ ! -e "$TEST_ROOT/pwned" ]
  [ ! -e "$TEST_ROOT/pwned2" ]
  [ "$(cfg X)" = "\$(touch $TEST_ROOT/pwned)" ]
  [ "$(cfg Z)" = '$HOME' ]
}

@test "ignora líneas inválidas con aviso y acepta sufijos en minúscula" {
  printf 'minuscula=1\nAGENT_EXTRA_ARGS_claude="--model x"\nBAD="sin cerrar\nexport FOO=1\n' >"$TEST_ROOT/c.conf"
  config_defaults
  run config_parse_file "$TEST_ROOT/c.conf"
  [ "$status" -eq 0 ]
  [[ $output == *"c.conf:1: línea ignorada"* ]]
  [[ $output == *"valor mal formado para BAD"* ]]
  [[ $output == *"c.conf:4: línea ignorada"* ]]
  config_parse_file "$TEST_ROOT/c.conf" 2>/dev/null
  [ "$(cfg AGENT_EXTRA_ARGS_claude)" = "--model x" ]
  [ -z "${RELAY_CFG[BAD]+x}" ]
}

@test "precedencia: env > machine.conf > default" {
  mkdir -p "$RELAY_CONFIG_DIR"
  printf 'MAX_WORKERS=3\nVALIDATION_LEVEL=full\n' >"$RELAY_CONFIG_DIR/machine.conf"
  export RELAY_MAX_WORKERS=5
  config_load_machine
  [ "$(cfg MAX_WORKERS)" = 5 ]
  [ "${RELAY_CFG_SRC[MAX_WORKERS]}" = env ]
  [ "$(cfg VALIDATION_LEVEL)" = full ]
  [ "$(cfg BASE_BRANCH)" = main ]
  [ "${RELAY_CFG_SRC[BASE_BRANCH]}" = default ]
}

@test "cfg_path expande ~ y cfg_int valida enteros" {
  config_defaults
  [ "$(cfg_path WORKSPACES_ROOT)" = "$HOME/Documents/Workspace" ]
  cfg_set MAX_WORKERS abc
  run cfg_int MAX_WORKERS
  [ "$status" -ne 0 ]
  [[ $output == *"debe ser un entero"* ]]
}

@test "avisa si machine.conf con token no es 600" {
  mkdir -p "$RELAY_CONFIG_DIR"
  printf 'TELEGRAM_BOT_TOKEN=abc\n' >"$RELAY_CONFIG_DIR/machine.conf"
  chmod 644 "$RELAY_CONFIG_DIR/machine.conf"
  run config_load_machine
  [[ $output == *"chmod 600"* ]]
}

@test "team.conf: resuelve alias, ignora basura y falla con alias desconocido" {
  printf 'juan=juanperez-gh\nana=ana-dev  # c\nMAL=x\npepe=con espacio\n' >"$TEST_ROOT/team.conf"
  team_load "$TEST_ROOT/team.conf" 2>/dev/null
  [ "$(team_handle juan)" = juanperez-gh ]
  [ "$(team_handle ana)" = ana-dev ]
  run team_handle pepe
  [ "$status" -ne 0 ]
  [[ $output == *"no está en team.conf"* ]]
}

@test "render_template inserta valores literales (incluido &)" {
  printf 'url={{URL}} t={{T}}\n' >"$TEST_ROOT/t.tpl"
  run render_template "$TEST_ROOT/t.tpl" URL 'https://x/?a=1&b=2' T 'A&B'
  [ "$output" = 'url=https://x/?a=1&b=2 t=A&B' ]
}

@test "print_table alinea por caracteres aunque haya UTF-8" {
  run bash -c 'source "$RELAY_HOME/lib/common.sh"; printf "A\tÁRBOL\tC\nxx\tlimpio\tz\n" | print_table'
  [ "${lines[0]}" = "A   ÁRBOL   C" ]
  [ "${lines[1]}" = "xx  limpio  z" ]
}
