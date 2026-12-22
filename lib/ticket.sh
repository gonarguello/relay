# shellcheck shell=bash
# Dónde vive un ticket en este nodo y cómo guardar/traer su trabajo entre máquinas.
#   nodo remoto: el directorio del ticket <ws>/.worktrees/<T>/ (un worktree por repo)
#   local:       los repos del workspace parados en la rama del ticket
# Requiere ws_load.

if [[ -n ${_RELAY_TICKET_LOADED:-} ]]; then return 0; fi
_RELAY_TICKET_LOADED=1

# shellcheck disable=SC2034 # globales del ticket ubicado, los leen comandos y worker
TK_TICKET='' TK_DIR='' TK_DOCS='' TK_BRANCH=''
declare -ga TK_CODE_DIRS=()

# ticket_from_context → ticket desde RELAY_TICKET, la rama del repo actual, el directorio del
# ticket (.worktrees/<T>) o la rama actual de docs.
ticket_from_context() {
  local top branch base
  if [[ -n ${RELAY_TICKET:-} ]]; then printf '%s' "$RELAY_TICKET"; return 0; fi
  if top=$(git rev-parse --show-toplevel 2>/dev/null); then
    branch=$(git_current_branch "$top")
    if ticket_valid "${branch#*/}"; then printf '%s' "${branch#*/}"; return 0; fi
  fi
  base=$(basename "$PWD")
  if [[ $(basename "$(dirname "$PWD")") == .worktrees ]] && ticket_valid "$base"; then
    printf '%s' "$base"
    return 0
  fi
  branch=$(git_current_branch "$WS_DOCS")
  if ticket_valid "${branch#*/}"; then printf '%s' "${branch#*/}"; return 0; fi
  return 1
}

# ticket_locate <ticket> — llena TK_DIR (donde trabaja el agente), TK_DOCS (vacío si docs no
# está en la rama del ticket), TK_BRANCH y TK_CODE_DIRS (repos de código en la rama).
ticket_locate() {
  local t=$1 tdir="$WS_ROOT/.worktrees/$1" repo dir
  TK_TICKET=$t TK_DIR=$WS_ROOT TK_DOCS='' TK_BRANCH='' TK_CODE_DIRS=()
  if [[ -d $tdir ]]; then
    TK_DIR=$tdir
    if [[ -d $tdir/$WS_DOCS_NAME ]]; then TK_DOCS=$tdir/$WS_DOCS_NAME; fi
    for repo in "${WS_REPOS[@]}"; do
      if [[ -d $tdir/$repo ]]; then TK_CODE_DIRS+=("$tdir/$repo"); fi
    done
  else
    TK_BRANCH=$(ticket_branch_in_repo "$WS_DOCS" "$t" 2>/dev/null || true)
    if [[ -n $TK_BRANCH && $(git_current_branch "$WS_DOCS") == "$TK_BRANCH" ]]; then TK_DOCS=$WS_DOCS; fi
    for repo in "${WS_REPOS[@]}"; do
      dir=$WS_ROOT/$repo
      if git_is_repo "$dir" && [[ $(git_current_branch "$dir") == */"$t" ]]; then TK_CODE_DIRS+=("$dir"); fi
    done
  fi
  if [[ -n $TK_DOCS ]]; then TK_BRANCH=$(git_current_branch "$TK_DOCS"); fi
  return 0
}

# ¿El repo tiene trabajo propio del ticket? (cambios sin commitear o commits sobre la base)
ticket_repo_touched() {
  local dir=$1 base n
  base=$(cfg BASE_BRANCH)
  git_is_clean "$dir" || return 0
  git_remote_branch_exists "$dir" "$base" || return 0
  n=$(g "$dir" rev-list --count "origin/$base..HEAD" 2>/dev/null || echo 0)
  ((n > 0))
}

# Docs y repos de código del ticket ubicado, en ese orden.
ticket_dirs() {
  if [[ -n $TK_DOCS ]]; then printf '%s\n' "$TK_DOCS"; fi
  if ((${#TK_CODE_DIRS[@]})); then printf '%s\n' "${TK_CODE_DIRS[@]}"; fi
}

# --- checkpoint del trabajo en curso (§11) ------------------------------------------------

# ticket_checkpoint_check — valida, sin tocar nada, que el trabajo del ticket se puede guardar.
ticket_checkpoint_check() {
  local dir
  [[ -n $TK_DOCS ]] || die "$WS_DOCS_NAME no está en la rama de $TK_TICKET"
  while IFS= read -r dir; do
    git_wip_check "$dir" "$TK_BRANCH"
  done < <(ticket_dirs)
}

# ticket_checkpoint <destino> — commitea los docs del ticket (handover incluido) y guarda en
# origin el trabajo de cada repo: la rama con sus commits y lo no commiteado en relay-wip/<T>.
# Imprime "repo<TAB>resultado" (wip | pushed | clean).
ticket_checkpoint() {
  local to=$1 dir t=$TK_TICKET res
  ticket_checkpoint_check
  g "$TK_DOCS" add -A -- "tickets/$t" 2>/dev/null || true
  if [[ -d $TK_DOCS/ui-prototypes/$t ]]; then g "$TK_DOCS" add -A -- "ui-prototypes/$t"; fi
  if ! g "$TK_DOCS" diff --cached --quiet; then
    g "$TK_DOCS" commit -q -m "docs($t): handover → $to"
  fi
  while IFS= read -r dir; do
    res=$(git_wip_checkpoint "$dir" "$TK_BRANCH" "$t")
    printf '%s\t%s\n' "$(basename "$dir")" "$res"
  done < <(ticket_dirs)
}

# ticket_layout <repos-de-código> → líneas de ubicación para los prompts del agente.
ticket_layout() {
  # shellcheck disable=SC2016 # los backticks son parte del texto del prompt
  if [[ $TK_DIR == "$WS_ROOT/.worktrees/"* ]]; then
    printf -- '- Directorio del ticket: %s (estás parado acá). Contiene un worktree por repo,\n  todos en la rama %s:\n  - docs: %s/\n  - código: %s' \
      "$TK_DIR" "$TK_BRANCH" "$WS_DOCS_NAME" "$1"
  else
    printf -- '- Workspace: %s (estás parado acá). Los repos del ticket están en la rama %s:\n  - docs: %s/\n  - código: %s\n  Si hace falta otro repo del workspace: `relay branch %s <repo>`.' \
      "$TK_DIR" "$TK_BRANCH" "$WS_DOCS_NAME" "${1:-(ninguno todavía)}" "$TK_TICKET"
  fi
}

# ticket_extra_docs → ", handover.md, question.md…" según existan.
ticket_extra_docs() {
  local f out=''
  for f in handover.md question.md answer.md; do
    if [[ -f $TK_DOCS/tickets/$TK_TICKET/$f ]]; then out+=", $f"; fi
  done
  printf '%s' "$out"
}

# --- spec.md -------------------------------------------------------------------------------

# spec_body ← stdin: el texto sin el frontmatter inicial (si lo tiene).
spec_body() {
  awk 'NR == 1 && $0 == "---" { fm = 1; next } fm && $0 == "---" { fm = 0; next } !fm { print }'
}

# spec_frontmatter ← stdin: solo el frontmatter inicial, con sus `---` (vacío si no tiene).
spec_frontmatter() {
  awk 'NR == 1 && $0 != "---" { exit } { print } NR > 1 && $0 == "---" { exit }'
}

# spec_read_source <archivo|-> → el texto de la spec que escribió el agente o el humano.
spec_read_source() {
  local src=$1 text
  if [[ $src == - ]]; then
    text=$(cat)
  else
    [[ -f $src ]] || die "no existe el archivo de la spec: $src"
    text=$(<"$src")
  fi
  [[ -n ${text//[[:space:]]/} ]] || die "la spec está vacía"
  printf '%s\n' "$text"
}

# spec_compose <frontmatter> <cuerpo> → spec completa
spec_compose() {
  local fm=$1 body=$2
  if [[ -n $fm ]]; then printf '%s\n\n' "$fm"; fi
  # sin líneas en blanco al principio del cuerpo
  printf '%s\n' "$body" | awk 'NF { p = 1 } p'
}

# spec_title_check <cuerpo> — avisa si falta el H1 (`relay pr` lo usa de título del PR).
spec_title_check() {
  grep -q '^# ' <<<"$1" || log_warn "la spec no tiene título (# <TICKET> — …): relay pr lo usa como título del PR"
}

# docs_worktree_commit <docs> <rama> <ruta-relativa> <contenido> <mensaje> — escribe y commitea
# un archivo en <rama> de docs sin tocar su checkout (worktree temporal). La rama tiene que
# existir localmente y no estar en otro worktree.
docs_worktree_commit() {
  local docs=$1 branch=$2 rel=$3 content=$4 msg=$5 wt rc=0
  wt=$(mktemp -d "${TMPDIR:-/tmp}/relay-docs-wt.XXXXXX")
  rmdir "$wt"
  g "$docs" worktree add -q "$wt" "$branch" 2>/dev/null ||
    die "no pude abrir $branch de $(basename "$docs") en un worktree temporal (¿está en otro worktree?)"
  mkdir -p "$(dirname "$wt/$rel")"
  printf '%s\n' "$content" >"$wt/$rel"
  g "$wt" add -- "$rel" || rc=1
  if ((!rc)) && ! g "$wt" diff --cached --quiet; then g "$wt" commit -q -m "$msg" || rc=1; fi
  g "$docs" worktree remove --force "$wt" || true
  ((!rc)) || die "no pude commitear $rel en $branch de $(basename "$docs")"
}
