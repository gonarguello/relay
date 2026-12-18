# shellcheck shell=bash
# relay status — estado de repos y tickets del workspace.
# F1: solo información local (git + gh). Cola remota y agentes se suman en F2.

cmd_status_usage() {
  cat <<'EOF'
Uso: relay status [--fetch] [--no-gh] [--remote]

Muestra cada repo (rama actual, cambios, distancia a origin/<base>) y cada ticket
con rama en el workspace, con su estado derivado:

  draft    hay spec en docs, ninguna rama de código
  ready    hay rama en algún repo de código
  parked   question.md sin answer.md posterior
  pr-open / in-review / need-input / merged   según el PR en GitHub

  --fetch   hace fetch antes (por defecto usa las refs locales)
  --no-gh   no consulta PRs
  --remote  agrega la cola de jobs del nodo remoto (REMOTE_MACHINE)
EOF
}

cmd_status() {
  local do_fetch=0 use_gh=1 show_remote=0
  while (($#)); do
    case $1 in
      -h | --help) cmd_status_usage; return 0 ;;
      --fetch) do_fetch=1; shift ;;
      --no-gh) use_gh=0; shift ;;
      --remote) show_remote=1; shift ;;
      *) die "argumento inesperado: $1" ;;
    esac
  done
  ws_load
  if ! gh_enabled; then use_gh=0; fi

  local base repo dir cur dirty ab
  base=$(cfg BASE_BRANCH)
  local -a repo_rows=()
  local -A t_docs=() t_code=() t_pr=()

  while IFS= read -r repo; do
    dir=$WS_ROOT/$repo
    if ! git_is_repo "$dir"; then
      repo_rows+=("$repo"$'\t'"(no clonado)"$'\t'"-"$'\t'"-")
      continue
    fi
    if ((do_fetch)); then git_fetch "$dir" || log_warn "$repo: fetch falló"; fi
    cur=$(git_current_branch "$dir")
    if git_is_clean "$dir"; then dirty=limpio; else dirty=modificado; fi
    ab=$(git_ahead_behind "$dir" HEAD "origin/$base")
    if [[ -n $ab ]]; then ab="+${ab% *}/-${ab#* }"; else ab=-; fi
    repo_rows+=("$repo"$'\t'"${cur:-detached}"$'\t'"$dirty"$'\t'"$ab")

    _status_collect_branches "$dir" "$repo" t_docs t_code
    if ((use_gh)) && [[ $repo != "$WS_DOCS_NAME" ]]; then
      _status_collect_prs "$dir" "$repo" t_pr
    fi
  done < <(ws_all_repos)

  {
    printf 'REPO\tRAMA\tÁRBOL\tVS %s\n' "$base"
    printf '%s\n' "${repo_rows[@]}"
  } | print_table

  if ((show_remote)); then
    printf '\n'
    log_head "Cola en $(remote_machine)"
    remote_worker list || log_warn "no pude consultar la cola remota"
  fi

  local -A tickets=()
  local t
  for t in "${!t_docs[@]}" "${!t_code[@]}"; do tickets[$t]=1; done
  if ((${#tickets[@]} == 0)); then
    printf '\n'
    log_info "no hay tickets con rama en este workspace (relay init <TICKET>)"
    return 0
  fi

  local -a rows=()
  local state branch repos pr
  while IFS= read -r t; do
    branch=${t_docs[$t]:-}
    state=$(_status_ticket_state "$t" "$branch" "${t_code[$t]:-}" "${t_pr[$t]:-}")
    repos=${t_code[$t]:-}
    repos=${repos# }
    pr=${t_pr[$t]:-}
    pr=${pr# }
    rows+=("$t"$'\t'"$state"$'\t'"${branch:--}"$'\t'"${repos:--}"$'\t'"${pr:--}")
  done < <(printf '%s\n' "${!tickets[@]}" | sort)

  printf '\n'
  {
    printf 'TICKET\tESTADO\tRAMA DOCS\tREPOS\tPR\n'
    printf '%s\n' "${rows[@]}"
  } | print_table
}

# shellcheck disable=SC2004 # namerefs a arrays asociativos
# Ramas de tickets (locales y de origin) → t_docs[ticket]=rama, t_code[ticket]+=" alias".
_status_collect_branches() {
  local dir=$1 repo=$2 type b ticket alias
  local -n _docs=$3 _code=$4
  alias=${WS_REPO_ALIAS[$repo]:-$repo}
  while IFS= read -r type; do
    while IFS= read -r b; do
      [[ -n $b ]] || continue
      ticket=${b#*/}
      ticket_valid "$ticket" || continue
      if [[ $repo == "$WS_DOCS_NAME" ]]; then
        _docs[$ticket]=$b
      elif [[ " ${_code[$ticket]:-} " != *" $alias "* ]]; then
        _code[$ticket]+=" $alias"
      fi
    done < <(
      git -C "$dir" for-each-ref --format='%(refname:strip=2)' "refs/heads/$type/"
      git -C "$dir" for-each-ref --format='%(refname:strip=3)' "refs/remotes/origin/$type/"
    )
  done < <(branch_types)
}

# shellcheck disable=SC2004
# PRs por ticket → t_pr[ticket]+=" alias#n:ESTADO[:labels]".
_status_collect_prs() {
  local dir=$1 repo=$2 b num state labels ticket alias
  local -n _pr=$3
  local -A seen=()
  alias=${WS_REPO_ALIAS[$repo]:-$repo}
  while IFS=$'\t' read -r b num state labels; do
    ticket=${b#*/}
    ticket_valid "$ticket" || continue
    [[ -z ${seen[$ticket]+x} ]] || continue
    seen[$ticket]=1
    _pr[$ticket]+=" $alias#$num:$state${labels:+:$labels}"
  done < <(gh_pr_lines "$dir")
}

# _status_ticket_state <ticket> <rama-docs> <repos-código> <prs>
_status_ticket_state() {
  local t=$1 branch=$2 code=$3 prs=$4 ref q a
  if [[ -n $prs ]]; then
    if [[ $prs == *relay:need-input* ]]; then echo need-input; return; fi
    if [[ $prs == *:OPEN* ]]; then
      if [[ $prs == *relay:reviewing* || $prs == *relay:waiting-review* ]]; then echo in-review; else echo pr-open; fi
      return
    fi
    if [[ $prs == *:MERGED* ]]; then echo merged; return; fi
  fi
  if [[ -n $branch ]] && ref=$(git_best_ref "$WS_DOCS" "$branch"); then
    if git_path_exists_at "$WS_DOCS" "$ref" "tickets/$t/question.md"; then
      q=$(git_path_ctime "$WS_DOCS" "$ref" "tickets/$t/question.md")
      a=$(git_path_ctime "$WS_DOCS" "$ref" "tickets/$t/answer.md")
      if [[ -z $a || ${q:-0} -gt $a ]]; then echo parked; return; fi
    fi
  fi
  if [[ -n $code ]]; then echo ready; return; fi
  if [[ -n $branch ]]; then echo draft; return; fi
  echo unknown
}
