# shellcheck shell=bash
# Review loop (docs/design.md §13): formato de los hallazgos, validación de lo que escriben
# reviewer y fixer, y el estado del loop en el nodo remoto. El script decide el flujo; los
# agentes solo escriben archivos en tickets/<T>/review/ (versionados en docs).

if [[ -n ${_RELAY_REVIEW_LOADED:-} ]]; then return 0; fi
_RELAY_REVIEW_LOADED=1

REVIEW_TAG_RE='^- \[(BLOCKER|MAJOR|MINOR)\] (R[0-9]+-[0-9]+)[[:space:]]+(.*)$'

review_dir() { printf '%s/tickets/%s/review' "$1" "$2"; }          # <docs> <T>
review_file() { printf '%s/review-%s.md' "$(review_dir "$1" "$2")" "$3"; } # <docs> <T> <R>
fix_file() { printf '%s/fix-%s.md' "$(review_dir "$1" "$2")" "$3"; }
followups_file() { printf '%s/tickets/%s/followups.md' "$1" "$2"; }

# review_marker <archivo> → "round verdict" del marcador <!-- relay-review round=N verdict=X -->
review_marker() {
  sed -nE 's/^<!-- relay-review round=([0-9]+) verdict=(LGTM|CHANGES|BLOCKER) -->[[:space:]]*$/\1 \2/p' "$1" | head -1
}

# review_findings <archivo> → TSV: tag id texto
review_findings() {
  local line
  while IFS= read -r line || [[ -n $line ]]; do
    if [[ $line =~ $REVIEW_TAG_RE ]]; then
      printf '%s\t%s\t%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"
    fi
  done <"$1"
}

# review_verdict <archivo> → LGTM | CHANGES | BLOCKER. Los tags mandan sobre el marcador:
# un BLOCKER es BLOCKER y un MAJOR nunca es LGTM.
review_verdict() {
  local f=$1 tags v
  tags=$(review_findings "$f" | cut -f1)
  v=$(review_marker "$f" | cut -d' ' -f2)
  if grep -qx BLOCKER <<<"$tags" || [[ $v == BLOCKER ]]; then echo BLOCKER
  elif grep -qx MAJOR <<<"$tags" || [[ $v == CHANGES ]]; then echo CHANGES
  else echo LGTM
  fi
}

# review_ids <archivo> [tag…] → IDs de los hallazgos (de esos tags, o todos)
review_ids() {
  local f=$1
  shift
  local tags=" ${*:-BLOCKER MAJOR MINOR} "
  review_findings "$f" | while IFS=$'\t' read -r tag id _; do
    if [[ $tags == *" $tag "* ]]; then printf '%s\n' "$id"; fi
  done
}

# review_check <archivo> <ronda> — valida lo que escribió el reviewer; los errores van al agente.
review_check() {
  local f=$1 r=$2 m round verdict line n=0 tags
  [[ -f $f ]] || die "no existe $f: escribí el review ahí (skill adversarial-review)"
  m=$(review_marker "$f")
  [[ -n $m ]] || die "falta el marcador en $f: la primera línea tiene que ser <!-- relay-review round=$r verdict=LGTM|CHANGES|BLOCKER -->"
  read -r round verdict <<<"$m"
  [[ $round == "$r" ]] || die "$f dice round=$round pero esta es la ronda $r"
  while IFS= read -r line || [[ -n $line ]]; do
    [[ $line == '- ['* ]] || continue
    [[ $line =~ $REVIEW_TAG_RE ]] ||
      die "hallazgo mal formado en $f: '$line' (formato: - [BLOCKER|MAJOR|MINOR] R$r-<n> \`archivo:línea\` — descripción)"
    [[ ${BASH_REMATCH[2]} == R"$r"-* ]] || die "el hallazgo ${BASH_REMATCH[2]} no es de la ronda $r (usá R$r-<n>)"
    n=$((n + 1))
  done <"$f"
  tags=$(review_findings "$f" | cut -f1)
  if grep -qx BLOCKER <<<"$tags" && [[ $verdict != BLOCKER ]]; then die "hay un [BLOCKER] en $f: el veredicto tiene que ser BLOCKER"; fi
  if grep -qx MAJOR <<<"$tags" && [[ $verdict == LGTM ]]; then die "hay un [MAJOR] en $f: el veredicto no puede ser LGTM"; fi
  if [[ $verdict != LGTM ]] && ((n == 0)); then die "veredicto $verdict sin hallazgos en $f"; fi
  local dup
  dup=$(review_ids "$f" | sort | uniq -d | head -1)
  [[ -z $dup ]] || die "el ID $dup está repetido en $f"
  return 0
}

# fix_check <archivo-fix> <archivo-review> <ronda> — el fixer responde cada MAJOR/MINOR por ID.
fix_check() {
  local f=$1 rf=$2 r=$3 id
  [[ -f $f ]] || die "no existe $f: escribí ahí la respuesta al review (skill pr-resolve-comments)"
  grep -qE "^<!-- relay-fix round=$r -->[[:space:]]*$" "$f" ||
    die "falta el marcador en $f: la primera línea tiene que ser <!-- relay-fix round=$r -->"
  while IFS= read -r id; do
    grep -qE "^- $id (Fixed|Won't fix)" "$f" ||
      die "falta la respuesta a $id en $f (formato: - $id Fixed (<sha>) — … | - $id Won't fix: <razón>)"
  done < <(review_ids "$rf" MAJOR MINOR)
}

# --- estado del loop (nodo remoto): state/reviews/<T>.json ------------------------------
# {ticket, workspace, branch, docs_url, repo_urls, prs: "repo:n,…", mode, reviewer, round, max,
#  status: reviewing|waiting-review|need-input|merging|followup|merged|manual,
#  reason, next: {type, round}, pending: [ids], updated_at}

rstate_file() { printf '%s/reviews/%s.json' "$(relay_state_dir)" "$1"; }
rstate_exists() { [[ -f $(rstate_file "$1") ]]; }
rstate_get() { jq -r "$2 // empty" "$(rstate_file "$1")" 2>/dev/null || true; } # <T> <filtro>

# rstate_update <T> <filtro jq> [args jq…]
rstate_update() {
  local t=$1 filter=$2 f
  shift 2
  f=$(rstate_file "$t")
  mkdir -p "$(dirname "$f")"
  [[ -f $f ]] || echo '{}' >"$f"
  jq "$@" --argjson now "$(date +%s)" "$filter | .updated_at = \$now" "$f" | write_atomic "$f"
}

# PRs del estado: "repo:n,…" → líneas "repo n"
rstate_prs() { rstate_get "$1" .prs | tr ',' '\n' | tr ':' ' ' | sed '/^$/d'; }
