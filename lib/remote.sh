# shellcheck shell=bash
# Operaciones contra el nodo remoto desde la máquina local, usando hc como transporte.

if [[ -n ${_RELAY_REMOTE_LOADED:-} ]]; then return 0; fi
_RELAY_REMOTE_LOADED=1

remote_machine() {
  local m
  m=$(cfg REMOTE_MACHINE)
  [[ -n $m ]] || die "configurá REMOTE_MACHINE en $(machine_conf_path) (nombre en: hc machine ls)"
  printf '%s' "$m"
}

# remote_worker <args…> → corre relay-worker en el nodo remoto.
remote_worker() {
  local m
  m=$(remote_machine)
  hc_remote_exec "$m" "${RELAY_REMOTE_TIMEOUT:-60}" relay-worker "$@"
}

remote_check() {
  local m
  m=$(remote_machine)
  remote_worker info >/dev/null 2>&1 ||
    die "no pude ejecutar relay-worker en '$m'. Revisá: hc machine ls (¿conectada?) y que relay esté instalado allá"
}

# ensure_remote_space <workspace> — crea (si falta) el space relay-<ws> en herdr-app y
# le avisa al worker su id para etiquetar los jobs. Nunca falla: sin ventana, el job corre igual.
ensure_remote_space() {
  local ws=$1 m name id folder
  if ! app_available; then
    log_warn "herdr-app no está abierto: el job corre igual. Para verlo después: relay view"
    return 0
  fi
  m=$(remote_machine)
  name="relay-$ws"
  id=$(app_find_space "$name" "$m")
  if [[ -z $id ]]; then
    folder=$(remote_worker ensure-dir "$ws") || { log_warn "no pude crear la carpeta del workspace en $m"; return 0; }
    id=$(app_new_space "$name" "$m" "$folder") || { log_warn "herdr-app no pudo crear el space $name"; return 0; }
    log_ok "space $name creado en herdr-app"
  fi
  remote_worker set-space "$ws" "$(space_bare_id "$id")" >/dev/null 2>&1 ||
    log_warn "no pude registrar el space en $m"
  return 0
}

# ws_repo_urls → "repo=url,repo=url…" de los repos de código clonados acá con origin.
ws_repo_urls() {
  local repo dir pairs=()
  for repo in "${WS_REPOS[@]}"; do
    dir=$WS_ROOT/$repo
    if git_is_repo "$dir" && git_has_origin "$dir"; then pairs+=("$repo=$(g "$dir" remote get-url origin)"); fi
  done
  join_by , "${pairs[@]}"
}

# remote_active <ticket> → "running <id>" | "pending <id>" | nada
remote_active() { remote_worker active "$1" || die "no pude consultar la cola de $(remote_machine)"; }
