# shellcheck shell=bash
# GitHub vía gh. Lectura de PRs para status (si gh no está o RELAY_NO_GH=1, se omite) y
# PRs del ticket para relay pr y el review loop (§10.11, §13). Siempre con -R <dueño/repo>:
# nunca depende del directorio actual ni del checkout.

if [[ -n ${_RELAY_GH_LOADED:-} ]]; then return 0; fi
_RELAY_GH_LOADED=1

GH_BIN=${RELAY_GH_BIN:-gh}

gh_enabled() { [[ -z ${RELAY_NO_GH:-} ]] && has_cmd "$GH_BIN"; }
_gh() { "$GH_BIN" "$@"; }

# gh_pr_lines <dir> → "rama<TAB>número<TAB>estado<TAB>labels" (el PR más nuevo primero).
gh_pr_lines() {
  local dir=$1
  (cd "$dir" && _gh pr list --state all --limit 200 \
    --json number,headRefName,state,labels \
    --jq '.[] | [.headRefName, (.number|tostring), .state, ([.labels[].name]|join(","))] | @tsv') 2>/dev/null
}

# gh_slug_of_url <url> → dueño/repo si es GitHub. RELAY_GH_ANY_HOST=1 (tests) acepta
# cualquier URL y usa local/<nombre>.
gh_slug_of_url() {
  local url=$1 s=''
  case $url in
    git@github.com:*) s=${url#git@github.com:} ;;
    ssh://git@github.com/*) s=${url#ssh://git@github.com/} ;;
    https://github.com/*) s=${url#https://github.com/} ;;
    *) if [[ -n ${RELAY_GH_ANY_HOST:-} ]]; then s="local/$(basename "$url")"; fi ;;
  esac
  s=${s%.git}
  s=${s%/}
  [[ $s =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || return 1
  printf '%s' "$s"
}

# gh_repo_slug <dir> → dueño/repo del origin del repo.
gh_repo_slug() {
  local url
  url=$(git -C "$1" remote get-url origin 2>/dev/null) || return 1
  gh_slug_of_url "$url"
}

# Labels de relay (§7): se crean/actualizan una vez por repo y proceso.
RELAY_LABELS=(
  "relay|5319e7|PR abierto por relay"
  "relay:reviewing|1d76db|relay: review automático en curso"
  "relay:waiting-review|fbca04|relay: esperando review de una persona"
  "relay:need-input|d93f0b|relay: el review loop necesita una decisión"
  "relay:merging|0e8a16|relay: mergeando (esperando checks)"
  "relay:manual|bfdadc|relay: lo sigue una persona a mano"
)
declare -gA _GH_LABELS_DONE=()
gh_ensure_labels() {
  local slug=$1 l name color desc
  [[ -z ${_GH_LABELS_DONE[$slug]:-} ]] || return 0
  for l in "${RELAY_LABELS[@]}"; do
    IFS='|' read -r name color desc <<<"$l"
    _gh label create "$name" -R "$slug" --color "$color" --description "$desc" --force >/dev/null 2>&1 ||
      { log_warn "$slug: no pude crear el label $name"; return 1; }
  done
  _GH_LABELS_DONE[$slug]=1
}

# gh_pr_open_for <slug> <rama> → número del PR abierto de esa rama, o nada.
gh_pr_open_for() {
  _gh pr list -R "$1" --head "$2" --state open --json number 2>/dev/null | jq -r '.[0].number // empty'
}

# gh_pr_create <slug> <base> <rama> <título> <archivo-body> [label…] → número
gh_pr_create() {
  local slug=$1 base=$2 head=$3 title=$4 body=$5 l out
  shift 5
  local -a args=(pr create -R "$slug" --base "$base" --head "$head" --title "$title" --body-file "$body")
  for l in "$@"; do args+=(--label "$l"); done
  out=$(_gh "${args[@]}" 2>&1) || { printf '%s\n' "$out" >&2; return 1; }
  out=$(grep -Eo 'https://[^ ]*/pull/[0-9]+' <<<"$out" | tail -1)
  [[ -n $out ]] || return 1
  printf '%s' "${out##*/}"
}

# gh_pr_view <slug> <n> → JSON con number,url,state,mergeStateStatus,labels,headRefName,headRefOid
gh_pr_view() {
  _gh pr view "$2" -R "$1" --json number,url,state,mergeStateStatus,labels,headRefName,headRefOid 2>/dev/null
}

# gh_pr_reviews <slug> <n> → JSON [{id, login, state, submitted_at, commit_id, body, url}]
# (todas las páginas; state: APPROVED | CHANGES_REQUESTED | COMMENTED | DISMISSED | PENDING)
gh_pr_reviews() {
  _gh api --paginate "repos/$1/pulls/$2/reviews" \
    --jq '.[] | {id, login: .user.login, state, submitted_at, commit_id, body: (.body // ""), url: .html_url}' 2>/dev/null |
    jq -sc .
}

# gh_review_comments <slug> <n> <review-id> → JSON [{path, line, body, url}] (comentarios en el código)
# Sale de los comentarios del PR filtrados por review: el endpoint por review no trae line.
gh_review_comments() {
  _gh api --paginate "repos/$1/pulls/$2/comments" \
    --jq ".[] | select(.pull_request_review_id == $3) | {path, line: (.line // .original_line), body, url: .html_url}" \
    2>/dev/null | jq -sc .
}

# Edición de PRs por la API REST: `gh pr edit` falla en gh viejos (≤ 2.4x) desde que GitHub
# deprecó Projects classic (lo consulta siempre). La API anda en cualquier versión.
gh_pr_body() { _gh api -X PATCH "repos/$1/pulls/$2" -F "body=@$3" >/dev/null; }
gh_pr_comment() { _gh pr comment "$2" -R "$1" --body-file "$3" >/dev/null; }

# gh_pr_labels <slug> <n> [+label|-label…] — quitar un label que no está no es error.
gh_pr_labels() {
  local slug=$1 n=$2 l rc=0
  shift 2
  local -a add=()
  for l in "$@"; do
    case $l in
      +*) add+=(-f "labels[]=${l#+}") ;;
      -*)
        if ! _gh api -X DELETE "repos/$slug/issues/$n/labels/$(jq -rn --arg l "${l#-}" '$l | @uri')" >/dev/null 2>&1; then
          # 404 si el PR no lo tenía: solo es error si sigue puesto
          if _gh api "repos/$slug/issues/$n/labels" --jq '.[].name' 2>/dev/null | grep -qxF -- "${l#-}"; then rc=1; fi
        fi
        ;;
    esac
  done
  if ((${#add[@]})); then _gh api -X POST "repos/$slug/issues/$n/labels" "${add[@]}" >/dev/null 2>&1 || rc=1; fi
  return $rc
}

gh_pr_add_reviewer() { _gh api -X POST "repos/$1/pulls/$2/requested_reviewers" -f "reviewers[]=$3" >/dev/null; }

# gh_pr_merge <slug> <n> <squash|merge|rebase> [auto] — borra la rama al mergear.
gh_pr_merge() {
  local -a args=(pr merge "$2" -R "$1" "--$3" --delete-branch)
  if [[ ${4:-} == auto ]]; then args+=(--auto); fi
  _gh "${args[@]}" 2>&1
}
