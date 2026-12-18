#!/usr/bin/env bats
# Adaptadores de agente: contrato, argv, diálogos, sesiones y preflight.

load helpers

setup() {
  setup_env
  source "$RELAY_HOME/lib/common.sh"
  source "$RELAY_HOME/lib/config.sh"
  source "$RELAY_HOME/lib/agents.sh"
  config_defaults
}

@test "todos los adaptadores cumplen el contrato" {
  for a in $(agents_available); do agent_load "$a"; done
  [ "$(agents_available | tr '\n' ' ')" = "claude codex " ]
}

@test "agent_load rechaza nombres desconocidos o con path" {
  run agent_load '../x'
  [ "$status" -ne 0 ]
  run agent_load antigravity
  [[ $output == *"agente desconocido"* ]]
}

@test "agent_resolve usa el default y respeta ALLOWED_AGENTS" {
  [ "$(agent_resolve '' DEFAULT_AGENT)" = claude ]
  cfg_set ALLOWED_AGENTS codex
  run agent_resolve claude DEFAULT_AGENT
  [[ $output == *"no admite el agente 'claude'"* ]]
  [ "$(agent_resolve codex DEFAULT_AGENT)" = codex ]
}

@test "claude: argv con session-id, extra args y prompt como un solo argumento" {
  agent_load claude
  cfg_set AGENT_EXTRA_ARGS_claude '--model opus'
  agent_argv start sid-1 'hacé "esto"; y aquello' argv
  [ "${argv[*]}" = 'claude --dangerously-skip-permissions --session-id sid-1 --model opus hacé "esto"; y aquello' ]
  [ "${#argv[@]}" = 7 ]
  agent_argv resume sid-1 'seguí' argv
  [ "${argv[3]}" = sid-1 ] && [ "${argv[2]}" = --resume ]
}

@test "codex: --no-daemon siempre, resume con id" {
  agent_load codex
  agent_argv start '' 'tarea' argv
  [ "${argv[*]}" = 'codex --no-daemon --dangerously-bypass-approvals-and-sandbox tarea' ]
  agent_argv resume abc 'seguí' argv
  [ "${argv[*]}" = 'codex --no-daemon --dangerously-bypass-approvals-and-sandbox resume abc seguí' ]
}

@test "claude: responde solo a los diálogos conocidos" {
  agent_load claude
  [ "$(agent_startup_dialog $'live\x1fblocked\x1fpermission\x1ftrust this folder\x1f0' '')" = "down enter" ]
  [ "$(agent_startup_dialog $'live\x1fnone\x1f\x1f\x1f0' 'WARNING Bypass Permissions mode ... Yes, I accept')" = "down enter" ]
  [ "$(agent_startup_dialog $'live\x1fblocked\x1f\x1fdialog open\x1f1' 'Try the new fullscreen renderer? 2. Not now')" = "down enter" ]
  [ -z "$(agent_startup_dialog $'live\x1fblocked\x1fquestion\x1fanswer: ¿rojo?\x1f1' 'Ask')" ]
  [ -z "$(agent_startup_dialog $'live\x1fblocked\x1fpermission\x1frun rm -rf\x1f1' '')" ]
}

@test "codex: detecta el diálogo de confianza por pantalla" {
  agent_load codex
  [ "$(agent_startup_dialog $'live\x1fnone\x1f\x1f\x1f0' 'Trust this folder? › 1. Trust and continue')" = enter ]
  [ -z "$(agent_startup_dialog $'live\x1fdone\x1f\x1f\x1f1' 'Ask Codex to do anything')" ]
}

@test "codex: descubre la sesión por cwd y fecha" {
  agent_load codex
  d=$HOME/.codex/sessions/2026/12/18
  mkdir -p "$d"
  printf '{"type":"session_meta","payload":{"session_id":"aaa","cwd":"/otro"}}\n' >"$d/rollout-1-aaa.jsonl"
  printf '{"type":"session_meta","payload":{"session_id":"bbb","cwd":"/wt/ACME-1"}}\n' >"$d/rollout-2-bbb.jsonl"
  [ "$(agent_discover_session /wt/ACME-1 0)" = bbb ]
  run agent_discover_session /wt/ACME-1 $(( $(date +%s) + 100 ))
  [ "$status" -ne 0 ]
}

@test "preflight de claude: backup, confianza y bypass; unpreflight revierte" {
  agent_load claude
  echo '{"projects":{"/x":{"hasTrustDialogAccepted":true}},"otro":1}' >"$HOME/.claude.json"
  mkdir -p "$HOME/.claude"; echo '{"theme":"dark"}' >"$HOME/.claude/settings.json"
  agent_preflight /ws 2>/dev/null
  [ "$(jq -r '.projects["/ws"].hasTrustDialogAccepted' "$HOME/.claude.json")" = true ]
  [ "$(jq -r '.otro' "$HOME/.claude.json")" = 1 ]
  [ "$(jq -r '.skipDangerousModePermissionPrompt' "$HOME/.claude/settings.json")" = true ]
  [ "$(jq -r '.theme' "$HOME/.claude/settings.json")" = dark ]
  ls "$HOME"/.claude.json.relay-bak.* >/dev/null
  while IFS= read -r l; do agent_unpreflight "$l"; done <"$RELAY_STATE_DIR/install-manifest"
  [ "$(jq -r '.projects["/ws"].hasTrustDialogAccepted // "none"' "$HOME/.claude.json")" = none ]
  [ "$(jq -r '.projects["/x"].hasTrustDialogAccepted' "$HOME/.claude.json")" = true ]
  [ "$(jq -r '.skipDangerousModePermissionPrompt // "none"' "$HOME/.claude/settings.json")" = none ]
}

@test "preflight de codex: agrega el bloque una vez y unpreflight lo quita" {
  agent_load codex
  mkdir -p "$HOME/.codex"
  printf 'model = "x"\n\n[projects."/x"]\ntrust_level = "trusted"\n' >"$HOME/.codex/config.toml"
  agent_preflight /ws 2>/dev/null
  agent_preflight /ws 2>/dev/null
  [ "$(grep -c '^\[projects."/ws"\]$' "$HOME/.codex/config.toml")" = 1 ]
  agent_unpreflight 'codex-trust /ws'
  ! grep -q '/ws' "$HOME/.codex/config.toml"
  grep -q '^\[projects."/x"\]$' "$HOME/.codex/config.toml"
  grep -q '^model = "x"$' "$HOME/.codex/config.toml"
}
