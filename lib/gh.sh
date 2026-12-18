# shellcheck shell=bash
# GitHub vía gh. En F1 solo lectura de PRs; si gh no está o RELAY_NO_GH=1, se omite.

if [[ -n ${_RELAY_GH_LOADED:-} ]]; then return 0; fi
_RELAY_GH_LOADED=1

gh_enabled() { [[ -z ${RELAY_NO_GH:-} ]] && has_cmd gh; }

# gh_pr_lines <dir> → "rama<TAB>número<TAB>estado<TAB>labels" (el PR más nuevo primero).
gh_pr_lines() {
  local dir=$1
  (cd "$dir" && gh pr list --state all --limit 200 \
    --json number,headRefName,state,labels \
    --jq '.[] | [.headRefName, (.number|tostring), .state, ([.labels[].name]|join(","))] | @tsv') 2>/dev/null
}
