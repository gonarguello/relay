# shellcheck shell=bash
# relay setup — configura un proyecto: <x>-docs/.relay/{project.conf,team.conf}. Con una
# terminal es un asistente (repos, validación, review, tracker, grupo de Telegram, commit);
# sin terminal (o con --yes) genera la config con lo detectado.

cmd_setup_usage() {
  cat <<'EOF'
Uso: relay setup [--docs <dir>] [--yes] [--force] [--telegram]

Configura la carpeta actual (la que contiene <proyecto>-docs y los repos de código) como
workspace de relay. Con una terminal pregunta paso a paso:

  - qué repos son del proyecto y la rama base
  - cómo se valida cada repo antes de pushear (sugiere según package.json, Makefile, …)
  - cómo se levanta la app, quién revisa los PRs (agentes o personas) y el tracker
  - si los avisos del proyecto van a un grupo de Telegram (lo vincula en el server)
  - commit y push de .relay/ en la rama base de docs (el server lee la config de ahí)

Si ya hay configuración, sus valores son los defaults (Enter los deja como están).

  --docs <dir>   repo de docs a usar (si hay más de un *-docs)
  --yes          sin preguntar: genera la config con lo detectado y no commitea
  --force        con --yes o sin terminal: sobrescribe una configuración existente
  --telegram     solo vincular (o cambiar) el grupo de Telegram del proyecto
EOF
}

cmd_setup() {
  local docs='' force=0 only_tg=0
  while (($#)); do
    case $1 in
      -h | --help) cmd_setup_usage; return 0 ;;
      --docs) [[ $# -ge 2 ]] || die "--docs requiere un valor"; docs=$2; shift 2 ;;
      --docs=*) docs=${1#*=}; shift ;;
      --force) force=1; shift ;;
      -y | --yes) UI_AUTO=1; shift ;;
      --telegram) only_tg=1; shift ;;
      *) die "argumento inesperado: $1" ;;
    esac
  done

  config_load_machine
  local root
  root=$(pwd -P)
  docs=$(_setup_find_docs "$root" "$docs")

  if ((only_tg)); then
    ws_load "$root"
    _setup_telegram
    return 0
  fi
  if ((UI_AUTO)) || ! ui_interactive; then
    _setup_auto "$root" "$docs" "$force"
  else
    _setup_wizard "$root" "$docs"
  fi
}

_setup_find_docs() { # <root> <--docs o ''> → ruta del repo de docs
  local root=$1 docs=$2 c
  local -a candidates=()
  if [[ -z $docs ]]; then
    for c in "$root"/*-docs; do
      if git_is_repo "$c"; then candidates+=("$c"); fi
    done
    ((${#candidates[@]} > 0)) || die "no encontré ningún repo *-docs en $root. relay se corre desde la carpeta del proyecto, que contiene <proyecto>-docs (specs y config) y los repos de código"
    ((${#candidates[@]} == 1)) || die "hay más de un *-docs; elegí uno con --docs"
    docs=${candidates[0]}
  else
    docs=$(cd "$docs" 2>/dev/null && pwd -P) || die "no existe $docs"
    [[ $(dirname "$docs") == "$root" ]] || die "el repo de docs tiene que estar en la raíz del workspace ($root)"
    git_is_repo "$docs" || die "$docs no es un repositorio git"
  fi
  printf '%s' "$docs"
}

_setup_code_repos() { # <root> <docs> → nombres de los repos git hermanos (sin docs)
  local d name
  for d in "$1"/*/; do
    d=${d%/}
    name=$(basename "$d")
    [[ $name == "$(basename "$2")" || $name == .* ]] && continue
    if git_is_repo "$d"; then printf '%s\n' "$name"; fi
  done
}

_setup_alias() { # <repo> <prefijo> → alias sugerido ([a-z0-9_])
  local a=${1#"$2"-}
  a=$(tr '[:upper:]' '[:lower:]' <<<"${a:-$1}" | tr -c 'a-z0-9_\n' '_')
  printf '%s' "$a"
}

_setup_base() { # <docs> → rama por defecto de origin
  local base
  base=$(git -C "$1" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true)
  base=${base#origin/}
  if [[ -z $base ]]; then
    if git_remote_branch_exists "$1" main || ! git_remote_branch_exists "$1" master; then base=main; else base=master; fi
  fi
  printf '%s' "$base"
}

# --- sin preguntas (comportamiento anterior) -----------------------------------------------

_setup_auto() {
  local root=$1 docs=$2 force=$3 conf_dir prefix name
  local -a repos=()
  conf_dir="$docs/.relay"
  if [[ -f $conf_dir/project.conf && $force -ne 1 ]]; then
    die "ya existe $conf_dir/project.conf (usá --force para sobrescribir, o corrélo con una terminal para revisarla)"
  fi
  prefix=$(basename "$docs" -docs)
  while IFS= read -r name; do repos+=("$name:$(_setup_alias "$name" "$prefix")"); done < <(_setup_code_repos "$root" "$docs")
  mkdir -p "$conf_dir"
  render_template "$RELAY_HOME/templates/project.conf" \
    PROJECT "$(basename "$root")" REPOS "$(join_by ' ' "${repos[@]}")" BASE_BRANCH "$(_setup_base "$docs")" \
    >"$conf_dir/project.conf"
  if [[ ! -f $conf_dir/team.conf || $force -eq 1 ]]; then
    cp "$RELAY_HOME/templates/team.conf" "$conf_dir/team.conf"
  fi
  log_ok "workspace $(basename "$root") configurado"
  log_info "repos detectados: ${repos[*]:-ninguno}"
  log_info "revisá $conf_dir/project.conf y team.conf, y commitealos en $(basename "$docs")"
  relay_log "setup $(basename "$root") repos=${repos[*]:-}"
}

# --- validación sugerida -------------------------------------------------------------------

# _setup_detect_validate <dir> → comando sugerido para validar el repo, o nada
_setup_detect_validate() {
  local d=$1 pm=npm s cmds=() run
  if [[ -f $d/package.json ]]; then
    if [[ -f $d/pnpm-lock.yaml ]]; then pm=pnpm
    elif [[ -f $d/yarn.lock ]]; then pm=yarn
    elif [[ -f $d/bun.lockb || -f $d/bun.lock ]]; then pm=bun
    fi
    for s in lint typecheck test; do
      if jq -e --arg s "$s" '.scripts[$s] // empty' "$d/package.json" >/dev/null 2>&1; then
        if [[ $s == test ]]; then run="$pm test"; else run="$pm run $s"; fi
        cmds+=("$run")
      fi
    done
    join_by ' && ' "${cmds[@]}"
  elif [[ -f $d/Makefile ]] && grep -qE '^check:' "$d/Makefile"; then echo 'make check'
  elif [[ -f $d/Makefile ]] && grep -qE '^test:' "$d/Makefile"; then echo 'make test'
  elif [[ -f $d/go.mod ]]; then echo 'go vet ./... && go test ./...'
  elif [[ -f $d/Cargo.toml ]]; then echo 'cargo test'
  elif [[ -f $d/pyproject.toml || -f $d/pytest.ini || -f $d/setup.py ]]; then echo 'pytest'
  elif [[ -f $d/Gemfile && -d $d/spec ]]; then echo 'bundle exec rspec'
  elif [[ -f $d/composer.json ]] && jq -e '.scripts.test // empty' "$d/composer.json" >/dev/null 2>&1; then echo 'composer test'
  fi
}

# --- asistente -----------------------------------------------------------------------------

_setup_wizard() {
  local root=$1 docs=$2 conf_dir docs_name prefix ref existed=0 name base
  conf_dir="$docs/.relay"
  docs_name=$(basename "$docs")
  prefix=${docs_name%-docs}

  ui_title "relay · configurar el proyecto «$(basename "$root")»"
  # config existente (en el árbol o en origin): sus valores son los defaults
  local src=''
  if [[ -f $conf_dir/project.conf ]]; then
    src=$conf_dir
  elif ref=$(_docs_conf_ref "$docs"); then
    src=$(mktemp -d "${TMPDIR:-/tmp}/relay-setup.XXXXXX")
    git -C "$docs" show "$ref:.relay/project.conf" >"$src/project.conf"
    git -C "$docs" show "$ref:.relay/team.conf" >"$src/team.conf" 2>/dev/null || true
  fi
  if [[ -n $src ]]; then
    existed=1
    config_load_project "$src/project.conf"
    team_load "$src/team.conf"
    ui_note "Ya hay configuración: lo que respondas la actualiza (Enter deja cada valor como está)."
  fi

  # 1. repos y alias
  local -a found=() repos=() aliases=()
  local -A old_alias=()
  local pair
  for pair in $(cfg REPOS); do old_alias[${pair%%:*}]=${pair#*:}; done
  mapfile -t found < <(_setup_code_repos "$root" "$docs")
  ((${#found[@]})) || die "no encontré repos de código en $root: cloná ahí los repos del proyecto (al lado de $docs_name) y volvé a correr relay setup"
  ui_title "Repos"
  ui_say "Docs: $docs_name · código: ${found[*]}"
  if ui_yesno "¿Son todos parte del proyecto?" s; then
    repos=("${found[@]}")
  else
    for name in "${found[@]}"; do
      local d=s
      if ((existed)) && [[ -z ${old_alias[$name]:-} ]]; then d=n; fi
      if ui_yesno "  ¿$name?" "$d"; then repos+=("$name"); fi
    done
    ((${#repos[@]})) || die "el proyecto necesita al menos un repo de código"
  fi
  # alias = nombre corto del repo para la config (VALIDATE_STANDARD_<alias>): no se pregunta,
  # el agente decide qué repos toca. Se conserva el que ya tenía; si no, el nombre sin <x>-.
  for name in "${repos[@]}"; do aliases+=("${old_alias[$name]:-$(_setup_alias "$name" "$prefix")}"); done
  base=$(cfg BASE_BRANCH)
  [[ $existed == 1 ]] || base=$(_setup_base "$docs")
  ui_input "Rama base" "$base" '^[A-Za-z0-9._/-]+$'
  base=$REPLY

  # 2. validación
  ui_title "Validación"
  ui_note "Antes de pushear, relay corre la validación de cada repo que tocó el agente; si falla, no pushea."
  local i a sug
  local -A validate=() # se pasa por nombre a _setup_write
  # shellcheck disable=SC2034
  for i in "${!repos[@]}"; do
    a=${aliases[i]}
    sug=$(cfg "VALIDATE_STANDARD_$a")
    [[ -n $sug ]] || sug=$(_setup_detect_validate "$root/${repos[i]}")
    ui_input "  $a: comando (Enter acepta; «-» para no validar)" "${sug:--}"
    if [[ $REPLY == - ]]; then validate[$a]=''; else validate[$a]=$REPLY; fi
  done

  # 3. app
  ui_title "App"
  ui_input "¿Cómo se levanta la app para probarla? (desde $(basename "$root")/; Enter: no hace falta)" "$(cfg START_CMD)"
  local start=$REPLY

  # 4. review
  ui_title "Review"
  local mode def=1
  [[ $(cfg REVIEW_MODE) == other ]] && def=2
  ui_choose "¿Quién revisa los PRs?" "$def" \
    "Agentes: uno revisa contra la spec, otro corrige, y relay mergea" \
    "Una persona del equipo, en GitHub (relay corrige lo que pida y mergea al aprobar)"
  if [[ $REPLY == 2 ]]; then mode=other; else mode=self; fi
  _setup_team "$mode"

  # 5. tracker
  _setup_tracker

  # escribir
  _setup_write "$root" "$docs" "$existed" "$base" "$start" "$mode" repos aliases validate
  [[ $src == "$conf_dir" || -z $src ]] || rm -rf "$src"

  # 6. Telegram y 7. commit
  ws_load "$root"
  _setup_telegram
  _setup_commit "$docs" "$base" "$existed"
  _setup_agents_note "$root" "$docs_name"

  ui_title "✔ Proyecto configurado"
  ui_say "Próximos pasos:"
  ui_say "1. Verificá: relay doctor"
  ui_say "2. Abrí Claude o Codex en $(basename "$root")/ y contale en qué querés trabajar: con la"
  ui_say "   skill relay arma el ticket y la spec con vos, y lo implementa ahí o en el server."
  relay_log "setup (asistente) $(basename "$root") repos=${repos[*]}"
}

# _setup_team <modo> — revisores en team.conf (obligatorio al menos uno en modo other)
SETUP_TEAM_NEW=()
_setup_team() {
  local mode=$1 u al k
  SETUP_TEAM_NEW=()
  if ((${#RELAY_TEAM[@]})); then
    local list=''
    for k in "${!RELAY_TEAM[@]}"; do list+="$k=@${RELAY_TEAM[$k]} "; done
    ui_note "En team.conf: $list"
  fi
  if [[ $mode == self ]]; then
    ui_yesno "¿Agregás personas que a veces revisen? (relay pr T --reviewer <alias>)" n || return 0
  fi
  while :; do
    if [[ $mode == other ]] && ((${#RELAY_TEAM[@]} + ${#SETUP_TEAM_NEW[@]} == 0)); then
      ui_input "Usuario de GitHub de quien revisa" '' '^[A-Za-z0-9](-?[A-Za-z0-9])*$'
    else
      ui_input "Usuario de GitHub de otra persona (Enter para terminar)" '' '^([A-Za-z0-9](-?[A-Za-z0-9])*)?$'
      [[ -n $REPLY ]] || break
    fi
    u=$REPLY
    if [[ -z ${RELAY_NO_GH:-} ]] && has_cmd gh && ! gh api "users/$u" >/dev/null 2>&1; then
      ui_note "GitHub no conoce a @$u"
      continue
    fi
    al=$(tr '[:upper:]' '[:lower:]' <<<"$u" | tr -c 'a-z0-9_.\n-' '-')
    SETUP_TEAM_NEW+=("$al=$u")
    ui_note "→ alias «$al»: relay pr <TICKET> --reviewer $al"
    ((UI_AUTO)) && break
  done
}

SETUP_TRACKER=() # CLAVE=valor
_setup_tracker() {
  local def=3 url key
  SETUP_TRACKER=()
  case $(cfg TRACKER) in jira) def=1 ;; linear) def=2 ;; esac
  ui_title "Tickets"
  ui_choose "¿Dónde están los tickets del proyecto?" "$def" "Jira" "Linear" "En otro lado, o en ninguno"
  case $REPLY in
    1)
      url=$(cfg TRACKER_URL_TEMPLATE)
      url=${url%/browse/\{TICKET\}}
      ui_input "URL de Jira (p. ej. https://acme.atlassian.net)" "$url" '^https?://[^ "]+$'
      url=${REPLY%/}
      ui_input "Clave del proyecto en Jira (la de ACME-123)" "$(cfg TRACKER_PROJECT)" '^[A-Z][A-Z0-9]+$'
      key=$REPLY
      SETUP_TRACKER=(TRACKER=jira "TRACKER_PROJECT=$key" "TRACKER_URL_TEMPLATE=$url/browse/{TICKET}")
      ;;
    2)
      url=$(cfg TRACKER_URL_TEMPLATE)
      url=${url#https://linear.app/}
      url=${url%%/*}
      ui_input "Workspace de Linear (lo que va en linear.app/<workspace>)" "$url" '^[A-Za-z0-9_-]+$'
      url=$REPLY
      ui_input "Clave del equipo en Linear (la de ENG-123)" "$(cfg TRACKER_PROJECT)" '^[A-Z][A-Z0-9]+$'
      key=$REPLY
      SETUP_TRACKER=(TRACKER=linear "TRACKER_PROJECT=$key" "TRACKER_URL_TEMPLATE=https://linear.app/$url/issue/{TICKET}")
      ;;
    *)
      SETUP_TRACKER=(TRACKER=none TRACKER_PROJECT= TRACKER_URL_TEMPLATE= TRACKER_DONE_STATUS=)
      return 0
      ;;
  esac
  ui_input "¿A qué estado pasa el ticket al mergear? (Enter: no lo toco)" "$(cfg TRACKER_DONE_STATUS)" '^[^"]*$'
  SETUP_TRACKER+=("TRACKER_DONE_STATUS=$REPLY")
  local name=Jira
  [[ ${SETUP_TRACKER[0]} == TRACKER=linear ]] && name=Linear
  ui_note "Los tickets de seguimiento los crea el agente del server con su conexión (MCP) a $name: configurala en Claude o Codex de esa máquina."
}

_setup_write() { # <root> <docs> <existed> <base> <start> <mode> <repos> <aliases> <validate>
  local root=$1 docs=$2 existed=$3 base=$4 start=$5 mode=$6 f t i kv ref
  local -n _repos=$7 _aliases=$8 _val=$9
  local conf_dir="$docs/.relay" pairs=()
  mkdir -p "$conf_dir"
  f=$conf_dir/project.conf
  if [[ ! -f $f ]]; then
    if ((existed)) && ref=$(_docs_conf_ref "$docs"); then
      git -C "$docs" show "$ref:.relay/project.conf" >"$f"
    else
      render_template "$RELAY_HOME/templates/project.conf" PROJECT "$(basename "$root")" REPOS '' BASE_BRANCH "$base" >"$f"
    fi
  fi
  for i in "${!_repos[@]}"; do pairs+=("${_repos[i]}:${_aliases[i]}"); done
  config_file_set "$f" REPOS "${pairs[*]}"
  config_file_set "$f" BASE_BRANCH "$base"
  config_file_set "$f" START_CMD "$start"
  config_file_set "$f" REVIEW_MODE "$mode"
  for i in "${!_aliases[@]}"; do config_file_set "$f" "VALIDATE_STANDARD_${_aliases[i]}" "${_val[${_aliases[i]}]}"; done
  for kv in "${SETUP_TRACKER[@]}"; do config_file_set "$f" "${kv%%=*}" "${kv#*=}"; done
  t=$conf_dir/team.conf
  if [[ ! -f $t ]]; then
    if ((existed)) && ref=$(_docs_conf_ref "$docs") && git -C "$docs" cat-file -e "$ref:.relay/team.conf" 2>/dev/null; then
      git -C "$docs" show "$ref:.relay/team.conf" >"$t"
    else
      cp "$RELAY_HOME/templates/team.conf" "$t"
    fi
  fi
  for kv in "${SETUP_TEAM_NEW[@]}"; do
    grep -q "^${kv%%=*}=" "$t" || printf '%s\n' "$kv" >>"$t"
  done
  log_ok "$(basename "$docs")/.relay/project.conf y team.conf escritos"
}

# --- Telegram ------------------------------------------------------------------------------

_setup_tg_worker() { # relay-worker en el nodo que tiene el bot
  if [[ $(cfg NODE) == remote ]]; then "$RELAY_HOME/bin/relay-worker" "$@"; else remote_worker "$@"; fi
}

_setup_telegram() {
  local info bot grp code st i
  ui_title "Telegram"
  if [[ $(cfg NODE) == local && -z $(cfg REMOTE_MACHINE) ]]; then
    ui_note "Sin server no hay bot de Telegram (los avisos quedan en la ventana)."
    return 0
  fi
  if ! info=$(_setup_tg_worker tg-info "$WS_NAME" 2>/dev/null); then
    ui_note "No pude consultar el server ($(cfg REMOTE_MACHINE)); el grupo se vincula después con: relay setup --telegram"
    return 0
  fi
  bot=$(jq -r .bot <<<"$info")
  grp=$(jq -r .group <<<"$info")
  if [[ $(jq -r .configured <<<"$info") != true ]]; then
    ui_note "El server no tiene el bot de Telegram configurado (se hace en su instalador). Los avisos quedan en la ventana."
    return 0
  fi
  if [[ -n $grp ]]; then
    ui_yesno "Este proyecto ya tiene su grupo de Telegram. ¿Lo dejo así?" s && return 0
  else
    ui_yesno "¿Las preguntas y avisos de este proyecto van a un grupo de Telegram? (si no, a tu chat con @$bot)" n || return 0
  fi
  if [[ $(jq -r .running <<<"$info") != true ]]; then
    ui_note "Ojo: relay-bot no está corriendo en el server; sin él el grupo no se puede vincular."
  fi
  code=$(_setup_tg_worker tg-pair "$WS_NAME") || { ui_note "no pude generar el código de vínculo"; return 0; }
  ui_say "1. Creá un grupo en Telegram (o usá uno que ya tengas) y agregá a @$bot."
  ui_say "2. En el grupo, mandá este mensaje:   /vincular@$bot $code"
  ui_note "Esperando… (el código vale 10 minutos; Ctrl+C para seguir sin grupo)"
  for ((i = 0; i < ${RELAY_PAIR_TRIES:-200}; i++)); do
    st=$(_setup_tg_worker tg-pair-status 2>/dev/null || echo '{}')
    if [[ $(jq -r '.state // ""' <<<"$st") == "done" && $(jq -r '.code // ""' <<<"$st") == "$code" ]]; then
      ui_note "✔ grupo «$(jq -r '.title // ""' <<<"$st")» vinculado a $WS_NAME"
      ui_note "Si alguien más del grupo tiene que poder responder: cuando escriba, el bot te manda por privado su ID y cómo autorizarlo."
      return 0
    fi
    sleep "${RELAY_PAIR_POLL:-3}"
  done
  ui_note "No llegó el mensaje de vínculo. Podés hacerlo después con: relay setup --telegram"
}

# --- commit --------------------------------------------------------------------------------

# _setup_agents_note <raíz> <docs> — AGENTS.md y CLAUDE.md en la raíz del workspace (no es un
# repo: es por máquina) con un bloque que les dice a los agentes que usen la skill relay.
# Idempotente: reemplaza el bloque entre marcadores y conserva el resto del archivo.
RELAY_NOTE_BEGIN='<!-- relay:begin (lo mantiene relay setup) -->'
RELAY_NOTE_END='<!-- relay:end -->'
_setup_agents_note() {
  local root=$1 docs_name=$2 f block tmp
  if git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1; then return 0; fi
  # shellcheck disable=SC2016 # los backticks son markdown
  block=$(printf '%s\n' "$RELAY_NOTE_BEGIN" \
    '## relay' '' \
    "Este workspace usa relay: cada ticket tiene su spec en \`$docs_name/tickets/<TICKET>/spec.md\`," \
    'se implementa acá o en el server y termina en un PR con review. Cuando el humano quiera' \
    'trabajar en algo (una idea, un bug, una feature, un ticket) o mover el trabajo entre' \
    'máquinas, usá la skill `relay`.' \
    "$RELAY_NOTE_END")
  if ! grep -qF "$RELAY_NOTE_BEGIN" "$root/AGENTS.md" "$root/CLAUDE.md" 2>/dev/null; then
    ui_title "Agentes"
    ui_yesno "¿Agrego una nota en $(basename "$root")/AGENTS.md y CLAUDE.md para que Claude y Codex usen relay ahí?" s || return 0
  fi
  for f in "$root/AGENTS.md" "$root/CLAUDE.md"; do
    tmp=$(mktemp "${TMPDIR:-/tmp}/relay-note.XXXXXX")
    if [[ -f $f ]] && grep -qF "$RELAY_NOTE_BEGIN" "$f"; then
      # el bloque por el entorno: el awk de macOS no acepta saltos de línea en -v
      RELAY_NOTE_BLOCK=$block awk -v b="$RELAY_NOTE_BEGIN" -v e="$RELAY_NOTE_END" '
        $0 == b { print ENVIRON["RELAY_NOTE_BLOCK"]; skip = 1; next }
        skip && $0 == e { skip = 0; next }
        !skip { print }' "$f" >"$tmp"
    else
      if [[ -s $f ]]; then { cat "$f"; printf '\n'; } >"$tmp"; fi
      printf '%s\n' "$block" >>"$tmp"
    fi
    if [[ -f $f ]] && cmp -s "$f" "$tmp"; then rm -f "$tmp"; continue; fi
    mv "$tmp" "$f"
    log_ok "nota de relay en $(basename "$root")/$(basename "$f")"
  done
}

# _setup_commit <docs> <base> <existed> — .relay/ a la rama base de docs (el server lee de
# origin). Si docs está en otra rama, commitea en un worktree temporal de origin/<base> y no
# toca el checkout.
_setup_commit() {
  local docs=$1 base=$2 existed=$3 msg cur wt
  if [[ -z $(git -C "$docs" status --porcelain -- .relay) ]] &&
    git -C "$docs" diff --quiet "origin/$base" -- .relay 2>/dev/null; then
    return 0
  fi
  ui_title "Guardar"
  if ((existed)); then msg="chore(relay): actualiza la configuración del proyecto"; else msg="chore(relay): configuración del proyecto para relay"; fi
  if ! ui_yesno "¿Commit y push de .relay/ en $(basename "$docs") ($base)? (el server lee la config de ahí)" s; then
    ui_note "Quedó sin commitear en $(basename "$docs")/.relay/: commitealo en $base cuando quieras."
    return 0
  fi
  git_fetch "$docs" || true
  cur=$(git_current_branch "$docs")
  if [[ $cur == "$base" ]]; then
    g "$docs" add .relay
    g "$docs" commit -q -m "$msg" -- .relay
    git_push_branch "$docs" "$base" || { log_warn "no pude pushear $base en $(basename "$docs"); pusheala a mano"; return 0; }
  else
    wt=$(mktemp -d "${TMPDIR:-/tmp}/relay-setup-wt.XXXXXX")
    rmdir "$wt"
    g "$docs" worktree add -q --detach "$wt" "origin/$base"
    rm -rf "$wt/.relay"
    cp -R "$docs/.relay" "$wt/.relay"
    g "$wt" add .relay
    g "$wt" commit -q -m "$msg" -- .relay
    if ! g "$wt" push -q origin "HEAD:$base" 2>/dev/null; then
      log_warn "no pude pushear a $base; el commit quedó en $wt"
      return 0
    fi
    g "$docs" worktree remove --force "$wt"
    # en tu rama, .relay vuelve a lo que tenía (o desaparece si no lo tenía): relay lee origin
    if git -C "$docs" cat-file -e "HEAD:.relay/project.conf" 2>/dev/null; then
      g "$docs" checkout -q HEAD -- .relay
      ui_note "Tu rama $cur tiene otra versión de .relay/: mergeá $base cuando puedas."
    else
      rm -rf "$docs/.relay"
    fi
  fi
  log_ok ".relay/ commiteado y pusheado en $(basename "$docs") ($base)"
}
