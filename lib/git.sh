# shellcheck shell=bash
# Helpers de git. Todas las funciones reciben el directorio del repo como primer argumento.

if [[ -n ${_RELAY_GIT_LOADED:-} ]]; then return 0; fi
_RELAY_GIT_LOADED=1

g() {
  local dir=$1
  shift
  git -C "$dir" "$@"
}

git_is_repo()  { git -C "$1" rev-parse --is-inside-work-tree >/dev/null 2>&1; }
git_is_clean() { [[ -z $(git -C "$1" status --porcelain 2>/dev/null) ]]; }
git_has_origin() { git -C "$1" remote get-url origin >/dev/null 2>&1; }
git_current_branch() { git -C "$1" symbolic-ref --quiet --short HEAD 2>/dev/null || true; }

git_local_branch_exists()  { git -C "$1" show-ref --verify --quiet "refs/heads/$2"; }
git_remote_branch_exists() { git -C "$1" show-ref --verify --quiet "refs/remotes/origin/$2"; }

# Falla con un mensaje claro si no es un repo git.
git_require_repo() {
  local dir=$1
  [[ -d $dir ]] || die "no existe el repo $(basename "$dir") en $(dirname "$dir")"
  git_is_repo "$dir" || die "$(basename "$dir") no es un repositorio git"
}

git_require_clean() {
  local dir=$1
  if ! git_is_clean "$dir"; then
    log_err "$(basename "$dir") tiene cambios sin commitear:"
    git -C "$dir" status --short >&2
    die "operación cancelada sin modificar nada. Commiteá o descartá esos cambios."
  fi
}

# git_fetch <dir> → fetch --prune de origin. Devuelve ≠0 si falla (red, auth).
git_fetch() {
  local dir=$1
  git_has_origin "$dir" || return 0
  git -C "$dir" fetch --prune --quiet origin
}

git_fetch_or_die() {
  git_fetch "$1" || die "no pude hacer fetch en $(basename "$1") (¿red o credenciales?)"
}

# git_ahead_behind <dir> <ref> <base> → "ahead behind"
git_ahead_behind() {
  git -C "$1" rev-list --left-right --count "$2...$3" 2>/dev/null | awk '{print $1, $2}'
}

# Deja el repo parado en la rama base, actualizada por fast-forward. Requiere árbol limpio.
git_checkout_base_updated() {
  local dir=$1 base name
  base=$(cfg BASE_BRANCH)
  name=$(basename "$dir")
  if git_local_branch_exists "$dir" "$base"; then
    g "$dir" checkout -q "$base"
  elif git_remote_branch_exists "$dir" "$base"; then
    g "$dir" checkout -q -b "$base" --track "origin/$base"
  else
    die "$name: no existe la rama base '$base'"
  fi
  if git_remote_branch_exists "$dir" "$base"; then
    g "$dir" merge -q --ff-only "origin/$base" ||
      die "$name: '$base' local divergió de origin/$base; resolvelo a mano"
  fi
}

# Actualiza la rama base sin hacer checkout (cuando el repo está en otra rama).
# Solo si es fast-forward. Imprime: updated | uptodate | diverged | missing
git_update_base_ref() {
  local dir=$1 base old new
  base=$(cfg BASE_BRANCH)
  if ! git_local_branch_exists "$dir" "$base" || ! git_remote_branch_exists "$dir" "$base"; then
    echo missing
    return 0
  fi
  old=$(g "$dir" rev-parse "refs/heads/$base")
  new=$(g "$dir" rev-parse "refs/remotes/origin/$base")
  if [[ $old == "$new" ]]; then
    echo uptodate
  elif g "$dir" merge-base --is-ancestor "$old" "$new"; then
    g "$dir" update-ref "refs/heads/$base" "$new" "$old"
    echo updated
  else
    echo diverged
  fi
}

# Tipos de rama válidos (BRANCH_TYPES).
branch_types() {
  local types
  read -ra types <<<"$(cfg BRANCH_TYPES)"
  printf '%s\n' "${types[@]}"
}

# ticket_type_resolve [tipo] → tipo validado (default: el primero de BRANCH_TYPES).
ticket_type_resolve() {
  local want=$1 t first=''
  while IFS= read -r t; do
    [[ -n $first ]] || first=$t
    if [[ $t == "$want" ]]; then
      printf '%s' "$t"
      return 0
    fi
  done < <(branch_types)
  if [[ -z $want && -n $first ]]; then
    printf '%s' "$first"
    return 0
  fi
  die "tipo de rama '$want' inválido (BRANCH_TYPES: $(cfg BRANCH_TYPES))"
}

# ticket_branch_in_repo <dir> <ticket> → rama existente (local u origin) del ticket.
ticket_branch_in_repo() {
  local dir=$1 ticket=$2 t
  while IFS= read -r t; do
    if git_local_branch_exists "$dir" "$t/$ticket" || git_remote_branch_exists "$dir" "$t/$ticket"; then
      printf '%s' "$t/$ticket"
      return 0
    fi
  done < <(branch_types)
  return 1
}

# Mejor ref para leer una rama: la local si existe, si no origin/<rama>.
git_best_ref() {
  local dir=$1 branch=$2
  if git_local_branch_exists "$dir" "$branch"; then
    printf '%s' "refs/heads/$branch"
  elif git_remote_branch_exists "$dir" "$branch"; then
    printf '%s' "refs/remotes/origin/$branch"
  else
    return 1
  fi
}

git_path_exists_at() { git -C "$1" cat-file -e "$2:$3" 2>/dev/null; }

# Epoch del último commit que tocó <path> en <ref> (vacío si nunca).
git_path_ctime() { git -C "$1" log -1 --format=%ct "$2" -- "$3" 2>/dev/null || true; }

# Cambia a la rama del ticket: la local, la de origin, o una nueva desde la base actualizada.
git_switch_ticket_branch() {
  local dir=$1 branch=$2 name
  name=$(basename "$dir")
  if git_local_branch_exists "$dir" "$branch"; then
    g "$dir" checkout -q "$branch"
    log_ok "$name: ya existía $branch (checkout)"
  elif git_remote_branch_exists "$dir" "$branch"; then
    g "$dir" checkout -q -b "$branch" --track "origin/$branch"
    log_ok "$name: $branch traída de origin"
  else
    git_checkout_base_updated "$dir"
    g "$dir" checkout -q -b "$branch"
    log_ok "$name: creada $branch desde $(cfg BASE_BRANCH)"
  fi
}

# Lista "ruta<TAB>rama" de los worktrees secundarios del repo.
git_worktrees() {
  local dir=$1 line path='' branch=''
  while IFS= read -r line; do
    case $line in
      worktree\ *) path=${line#worktree } ;;
      branch\ *) branch=${line#branch refs/heads/} ;;
      '')
        if [[ -n $path ]]; then printf '%s\t%s\n' "$path" "$branch"; fi
        path='' branch=''
        ;;
    esac
  done < <(git -C "$dir" worktree list --porcelain; echo)
}

# git_worktree_of_branch <dir> <rama> → ruta del worktree (incluido el principal) que la tiene.
git_worktree_of_branch() {
  local path branch
  while IFS=$'\t' read -r path branch; do
    if [[ $branch == "$2" ]]; then
      printf '%s' "$path"
      return 0
    fi
  done < <(git_worktrees "$1")
  return 0
}

# git_push_branch <dir> <rama> — push -u a origin. Conserva el código de salida y, si falla,
# muestra el error sin el ruido "remote: Create a pull request…" de GitHub.
git_push_branch() {
  local out
  if out=$(git -C "$1" push -q -u origin "$2" 2>&1); then return 0; fi
  grep -v '^remote:' <<<"$out" >&2 || true
  return 1
}

# git_branch_sync_state <dir> <rama> → new | ahead | uptodate | behind | diverged
# (rama local respecto de origin/<rama>; requiere fetch previo)
git_branch_sync_state() {
  local dir=$1 b=$2 l r
  git_remote_branch_exists "$dir" "$b" || { echo new; return 0; }
  l=$(git -C "$dir" rev-parse "refs/heads/$b")
  r=$(git -C "$dir" rev-parse "refs/remotes/origin/$b")
  if [[ $l == "$r" ]]; then echo uptodate
  elif git -C "$dir" merge-base --is-ancestor "$r" "$l"; then echo ahead
  elif git -C "$dir" merge-base --is-ancestor "$l" "$r"; then echo behind
  else echo diverged
  fi
}
