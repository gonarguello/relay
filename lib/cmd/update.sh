# shellcheck shell=bash
# relay update — trae la última versión de relay y repite la instalación.

cmd_update_usage() {
  cat <<'EOF'
Uso: relay update [--ref <rama|tag>] [--remote]

Actualiza el clone de relay de esta máquina (el que usan los comandos instalados) y vuelve
a correr install.sh con las mismas opciones de la última instalación: re-enlaza comandos y
skills y, si estaban instalados, reinicia relay-bot y relay-poll.timer.

  --ref <ref>   rama o tag a usar (default: seguir la rama actual)
  --remote      actualiza el nodo remoto (REMOTE_MACHINE) en vez de esta máquina

Después: relay doctor --remote confirma que las dos máquinas tienen el mismo commit.
EOF
}

cmd_update() {
  local ref='' remote=0
  while (($#)); do
    case $1 in
      -h | --help) cmd_update_usage; return 0 ;;
      --ref) ref=${2:-}; [[ -n $ref ]] || die "falta el valor de --ref"; shift 2 ;;
      --remote) remote=1; shift ;;
      *) die "argumento inesperado: $1" ;;
    esac
  done
  config_load_machine
  if ((remote)); then
    local -a args=(relay update)
    if [[ -n $ref ]]; then args+=(--ref "$ref"); fi
    hc_remote_exec "$(remote_machine)" 600 "${args[@]}"
    return
  fi
  local h=$RELAY_HOME old new branch n
  git -C "$h" rev-parse --git-dir >/dev/null 2>&1 || die "$h no es un clone de git: reinstalá con get.sh"
  [[ -z $(git -C "$h" status --porcelain) ]] || die "$h tiene cambios locales; no lo actualizo"
  old=$(git -C "$h" rev-parse HEAD)
  git -C "$h" fetch -q --tags --prune origin || die "no pude traer cambios de origin"
  if [[ -n $ref ]]; then
    if git -C "$h" show-ref -q --verify "refs/remotes/origin/$ref"; then
      git -C "$h" checkout -q -B "$ref" "origin/$ref"
    else
      git -C "$h" checkout -q "$ref" || die "no existe la rama o tag '$ref'"
    fi
  else
    branch=$(git_current_branch "$h")
    [[ -n $branch ]] || die "relay está fijado en $(git -C "$h" describe --tags --always): usá --ref <rama|tag>"
    git -C "$h" merge -q --ff-only "origin/$branch" || die "$branch local divergió de origin/$branch"
  fi
  new=$(git -C "$h" rev-parse HEAD)
  if [[ $old == "$new" ]]; then
    log_ok "relay ya está al día ($(git -C "$h" rev-parse --short HEAD))"
    return 0
  fi
  n=$(git -C "$h" rev-list --count "$old..$new" 2>/dev/null || echo '?')
  log_ok "relay: $(git -C "$h" rev-parse --short "$old") → $(git -C "$h" rev-parse --short "$new") ($n commit(s))"
  relay_log "update ${old:0:7} → ${new:0:7}"
  local -a iargs=()
  if [[ -f $(relay_state_dir)/install-args ]]; then mapfile -t iargs <"$(relay_state_dir)/install-args"; fi
  log_info "reinstalando: install.sh ${iargs[*]}"
  # el install.sh nuevo, con el bash actual (>= 5)
  exec "$BASH" "$h/install.sh" "${iargs[@]}"
}
