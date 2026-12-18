# shellcheck shell=bash
# Adaptador: Codex CLI. Contrato en docs/design.md §8.0.
# shellcheck disable=SC2034,SC2088,SC2016 # AGENT_* las lee lib/agents.sh; "~" se expande al usarse; filtros jq literales

AGENT_NAME=codex
AGENT_BIN=codex
AGENT_HC_APP=codex
AGENT_SESSION_MODE=discover
AGENT_QUESTION_MODE=relay-ask
AGENT_SKILLS_DIR='~/.codex/skills'
AGENT_INSTRUCTIONS_ALIAS=''

# --no-daemon es obligatorio bajo hc: sin él los comandos corren fuera del terminal.
agent_start_argv() {
  local prompt=$2 extra=()
  agent_extra_args extra
  printf '%s\0' codex --no-daemon --dangerously-bypass-approvals-and-sandbox "${extra[@]}" "$prompt"
}

agent_resume_argv() {
  local sid=$1 prompt=$2 extra=()
  agent_extra_args extra
  printf '%s\0' codex --no-daemon --dangerously-bypass-approvals-and-sandbox "${extra[@]}" resume "$sid" "$prompt"
}

# agent_discover_session <cwd> <desde-epoch> → session id del rollout más nuevo con ese cwd.
agent_discover_session() {
  local cwd=$1 since=$2 f mtime meta
  local dir="${CODEX_HOME:-$HOME/.codex}/sessions"
  [[ -d $dir ]] || return 1
  while IFS= read -r f; do
    mtime=$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f")
    ((mtime >= since)) || continue
    meta=$(head -n 1 "$f")
    if [[ $(jq -r 'select(.type == "session_meta") | .payload.cwd // empty' <<<"$meta" 2>/dev/null) == "$cwd" ]]; then
      jq -r '.payload.session_id // .payload.id' <<<"$meta"
      return 0
    fi
  done < <(find "$dir" -name 'rollout-*.jsonl' -type f 2>/dev/null | sort -r | head -n 50)
  return 1
}

# agent_session_exists <session_id> <cwd> — ¿hay rollout de esa sesión en este nodo?
agent_session_exists() {
  local dir="${CODEX_HOME:-$HOME/.codex}/sessions"
  [[ $1 =~ ^[0-9a-f-]{36}$ && -d $dir ]] || return 1
  [[ -n $(find "$dir" -name "rollout-*-$1.jsonl" -print -quit 2>/dev/null) ]]
}

agent_startup_dialog() {
  local screen=$2
  if [[ $screen == *"Trust this folder?"* && $screen == *"Trust and continue"* ]]; then
    echo "enter"
  fi
}

# Preflight: confía WORKSPACES_ROOT en ~/.codex/config.toml.
agent_preflight() {
  local root=$1 cfgf="${CODEX_HOME:-$HOME/.codex}/config.toml" header
  header="[projects.\"$root\"]"
  mkdir -p "$(dirname "$cfgf")"
  if grep -qxF "$header" "$cfgf" 2>/dev/null; then
    log_ok "codex: $root ya estaba configurado"
    return 0
  fi
  backup_once "$cfgf"
  printf '\n%s\ntrust_level = "trusted"\n' "$header" >>"$cfgf"
  manifest_add "codex-trust $root"
  log_ok "codex: $root marcado como confiable"
}

agent_unpreflight() {
  local line=$1 cfgf="${CODEX_HOME:-$HOME/.codex}/config.toml" root tmp
  [[ $line == "codex-trust "* && -f $cfgf ]] || return 0
  root=${line#codex-trust }
  tmp=$(mktemp "$cfgf.relay-tmp.XXXXXX")
  # quita el bloque [projects."<root>"] que agregó relay (encabezado + sus claves)
  awk -v h="[projects.\"$root\"]" '
    $0 == h { skip = 1; next }
    skip && /^\[/ { skip = 0 }
    !skip { print }
  ' "$cfgf" >"$tmp"
  chmod "$(file_mode "$cfgf")" "$tmp"
  mv "$tmp" "$cfgf"
}
