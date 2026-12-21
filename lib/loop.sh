# shellcheck shell=bash
# Review loop en el nodo remoto (docs/design.md §13.2–§13.5): qué pasa al terminar cada job
# review/fix/followup, need-input, merge de los PRs y de docs, y cierre. Lo usa relay-worker
# (requiere ws_root_for, job_log y la cola). Los agentes solo escriben archivos; acá se decide.

if [[ -n ${_RELAY_LOOP_LOADED:-} ]]; then return 0; fi
_RELAY_LOOP_LOADED=1

LT='' # ticket del loop cargado
declare -ga LP_REPO=() LP_NUM=() LP_SLUG=()

loop_log() {
  if [[ -n ${JOB[JOB_ID]:-} ]]; then job_log "${JOB[JOB_ID]}" "$*"; else relay_log "loop $LT: $*"; log_info "$*"; fi
}

lnotify() { notify_push "$1" "${JOB[JOB_ID]:-}" "$(rstate_get "$LT" .workspace)" "$LT" "$2"; }

# loop_load <T> — carga el estado del review, el workspace (config desde origin), el ticket
# y los PRs (LP_REPO/LP_NUM/LP_SLUG).
loop_load() {
  local t=$1 root url repo n slug pair
  local -a pairs=()
  local -A urls=()
  LT=$t
  rstate_exists "$t" || die "$t no tiene un review en este nodo (se arranca con relay pr)"
  root=$(ws_root_for "$(rstate_get "$t" .workspace)")
  url=$(rstate_get "$t" .docs_url)
  # en modo other puede que ningún job haya corrido en este nodo: clonar lo que falte
  if [[ -n $url ]]; then
    ensure_clone "$root/$(basename "$url" .git)" "$url"
    git_fetch_or_die "$root/$(basename "$url" .git)"
  fi
  ws_load "$root"
  IFS=',' read -ra pairs <<<"$(rstate_get "$t" .repo_urls)"
  for pair in "${pairs[@]}"; do
    if [[ $pair == *=* ]]; then urls[${pair%%=*}]=${pair#*=}; fi
  done
  LP_REPO=() LP_NUM=() LP_SLUG=()
  while read -r repo n; do
    [[ -n $repo && $n =~ ^[0-9]+$ ]] || continue
    if [[ ! -d $WS_ROOT/$repo/.git && -n ${urls[$repo]:-} ]]; then ensure_clone "$WS_ROOT/$repo" "${urls[$repo]}"; fi
    slug=$(gh_repo_slug "$WS_ROOT/$repo") || die "$repo: no pude obtener el repo de GitHub de su origin"
    LP_REPO+=("$repo") LP_NUM+=("$n") LP_SLUG+=("$slug")
  done < <(rstate_prs "$t")
  ((${#LP_REPO[@]})) || die "el review de $t no tiene PRs registrados"
  ticket_locate "$t"
}

loop_links() { # → "repo#n url" por línea
  local i
  for i in "${!LP_REPO[@]}"; do
    printf '%s#%s https://github.com/%s/pull/%s\n' "${LP_REPO[$i]}" "${LP_NUM[$i]}" "${LP_SLUG[$i]}" "${LP_NUM[$i]}"
  done
}

loop_comment() { # <archivo>
  local i
  for i in "${!LP_REPO[@]}"; do
    gh_pr_comment "${LP_SLUG[$i]}" "${LP_NUM[$i]}" "$1" ||
      loop_log "no pude comentar en ${LP_REPO[$i]}#${LP_NUM[$i]}"
  done
}

loop_labels() { # [+label|-label…]
  local i
  for i in "${!LP_REPO[@]}"; do
    gh_pr_labels "${LP_SLUG[$i]}" "${LP_NUM[$i]}" "$@" ||
      loop_log "no pude cambiar los labels de ${LP_REPO[$i]}#${LP_NUM[$i]}"
  done
}

# loop_post <archivo> — publica un archivo del loop en los PRs, con un pie de relay.
loop_post() {
  local tmp
  tmp=$(mktemp "${TMPDIR:-/tmp}/relay-comment.XXXXXX")
  {
    cat "$1"
    printf '\n\n<sub>relay · %s%s</sub>\n' "${JOB[TYPE]:-loop}" "${JOB[JOB_ID]:+ · job ${JOB[JOB_ID]}}"
  } >"$tmp"
  loop_comment "$tmp"
  rm -f "$tmp"
}

# loop_enqueue <tipo> <ronda> → JOB_ID (en un subshell: no pisa el JOB actual)
loop_enqueue() {
  local t=$LT
  (queue_enqueue "$1" "TICKET=$t" "WORKSPACE=$(rstate_get "$t" .workspace)" \
    "BRANCH=$(rstate_get "$t" .branch)" "DOCS_URL=$(rstate_get "$t" .docs_url)" \
    "REPO_URLS=$(rstate_get "$t" .repo_urls)" "PR=$(rstate_get "$t" .prs)" "ROUND=$2" ORIGIN=loop)
}

# need_input <motivo> <próximo paso: review|fix|merge|followup|docs> [ronda]
# Frena el loop hasta que el humano decida: continue | merge | takeover (§13.4).
need_input() {
  local reason=$1 next=$2 round=${3:-0} tmp t=$LT
  # shellcheck disable=SC2016 # variables de jq
  rstate_update "$t" '.status = "need-input" | .reason = $r | .next = {type: $n, round: ($k | tonumber)}' \
    --arg r "$reason" --arg n "$next" --arg k "$round"
  loop_labels +relay:need-input -relay:reviewing -relay:merging -relay:waiting-review
  tmp=$(mktemp "${TMPDIR:-/tmp}/relay-comment.XXXXXX")
  cat >"$tmp" <<EOF
<!-- relay-need-input -->
### relay necesita una decisión

$reason

Opciones (desde la Mac, el nodo remoto o los botones de Telegram):
- \`relay review $t continue\` — otra ronda (o reintentar el paso que falló)
- \`relay review $t merge\` — mergear y crear tickets de seguimiento con los pendientes
- \`relay review $t takeover\` — lo sigue una persona a mano
EOF
  loop_comment "$tmp"
  rm -f "$tmp"
  loop_log "need-input: $reason"
  lnotify need-input "$reason"
}

# --- después de cada job -----------------------------------------------------------------

# loop_after <resultado> — lo llama el worker al cerrar un job review/fix/followup (JOB cargado).
loop_after() {
  local result=$1 t=${JOB[TICKET]} r=${JOB[ROUND]:-0} st
  case ${JOB[TYPE]} in review | fix | followup) ;; *) return 0 ;; esac
  if ! rstate_exists "$t"; then
    job_log "${JOB[JOB_ID]}" "no hay estado de review de $t: el loop no sigue"
    return 0
  fi
  st=$(rstate_get "$t" .status)
  review_lock "$t" || { job_log "${JOB[JOB_ID]}" "el review de $t está ocupado: el loop no sigue"; return 1; }
  st=$(rstate_get "$t" .status)
  if [[ $st == manual || $st == merged ]]; then
    job_log "${JOB[JOB_ID]}" "el review de $t está en '$st': el loop no sigue"
    return 0
  fi
  loop_load "$t"
  case ${JOB[TYPE]}:$result in
    review:finished) loop_after_review "$r" ;;
    fix:finished) loop_after_fix "$r" ;;
    followup:finished) loop_after_followup ;;
    followup:*)
      lnotify error "los tickets de seguimiento no se crearon ($result): los pendientes quedan en review/"
      loop_finish
      ;;
    review:*) need_input "El review de la ronda $r terminó sin veredicto ($result)." review "$r" ;;
    fix:*) need_input "El fix de la ronda $r terminó sin completarse ($result)." fix "$r" ;;
  esac
}

loop_after_review() {
  local r=$1 f out v max t=$LT
  local -a ids=()
  f=$(review_file "$TK_DOCS" "$t" "$r")
  if ! out=$( (review_check "$f" "$r") 2>&1); then
    need_input "El review de la ronda $r no tiene el formato esperado: $(tail -n 1 <<<"$out")" review "$r"
    return 0
  fi
  v=$(review_verdict "$f")
  max=$(rstate_get "$t" .max)
  # shellcheck disable=SC2016
  rstate_update "$t" '.round = ($r | tonumber) | .verdict = $v' --arg r "$r" --arg v "$v"
  loop_post "$f"
  loop_log "review ronda $r/$max: $v ($(review_ids "$f" | wc -l | tr -d ' ') hallazgos)"
  case $v in
    LGTM)
      mapfile -t ids < <(review_ids "$f" MINOR)
      loop_merge "${ids[@]}"
      ;;
    BLOCKER) need_input "Ronda $r: hay un [BLOCKER] (ver el review en el PR)." fix "$r" ;;
    CHANGES)
      if ((r >= max)); then
        mapfile -t ids < <(review_ids "$f" MAJOR)
        if ((${#ids[@]})); then
          need_input "Después de $r ronda(s) quedan [MAJOR] pendientes: ${ids[*]}." fix "$r"
        else
          mapfile -t ids < <(review_ids "$f" MINOR)
          loop_merge "${ids[@]}"
        fi
      else
        # shellcheck disable=SC2016
        rstate_update "$t" '.status = "reviewing"'
        loop_log "encolado el fix de la ronda $r: $(loop_enqueue fix "$r")"
      fi
      ;;
  esac
}

loop_after_fix() {
  local r=$1 out t=$LT who i
  if ! out=$( (fix_check "$(fix_file "$TK_DOCS" "$t" "$r")" "$(loop_review_src "$t" "$r")" "$r") 2>&1); then
    need_input "La respuesta al review de la ronda $r no tiene el formato esperado: $(tail -n 1 <<<"$out")" fix "$r"
    return 0
  fi
  loop_post "$(fix_file "$TK_DOCS" "$t" "$r")"
  if [[ $(rstate_get "$t" .mode) == other ]]; then
    # modo other: la próxima ronda la decide la persona; se le pide review de nuevo
    who=$(rstate_get "$t" .reviewer)
    # shellcheck disable=SC2016
    rstate_update "$t" '.status = "waiting-review"'
    loop_labels +relay:waiting-review -relay:reviewing
    for i in "${!LP_REPO[@]}"; do
      gh_pr_add_reviewer "${LP_SLUG[$i]}" "${LP_NUM[$i]}" "$who" ||
        loop_log "no pude pedirle review a @$who en ${LP_REPO[$i]}#${LP_NUM[$i]}"
    done
    loop_log "review pedido de nuevo a @$who"
    return 0
  fi
  # shellcheck disable=SC2016
  rstate_update "$t" '.status = "reviewing"'
  loop_log "encolado el review de la ronda $((r + 1)): $(loop_enqueue review $((r + 1)))"
}

loop_after_followup() {
  local f
  f=$(followups_file "$TK_DOCS" "$LT")
  if [[ -f $f ]]; then loop_post "$f"; fi
  loop_finish
}

# --- modo other: review de una persona (§13.3) -----------------------------------------------

# review_lock <T> [-n] — serializa poll, relay review y el cierre de jobs sobre un mismo ticket.
# -n: no espera (poll saltea el ticket si está ocupado). review_unlock lo suelta.
REVIEW_LOCK_FD=''
review_lock() {
  local f
  f="$(relay_state_dir)/locks/review-$1.lock"
  mkdir -p "${f%/*}"
  exec {REVIEW_LOCK_FD}>"$f"
  if [[ ${2:-} == -n ]]; then
    "${FLOCK_BIN:-flock}" -n "$REVIEW_LOCK_FD"
  else
    "${FLOCK_BIN:-flock}" -w 120 "$REVIEW_LOCK_FD"
  fi
}
review_unlock() {
  if [[ -n $REVIEW_LOCK_FD ]]; then exec {REVIEW_LOCK_FD}>&-; fi
  REVIEW_LOCK_FD=''
}

# Los reviews de una persona los escribe relay en el estado (reviews/<T>/review-<R>.md) y el
# job fix los lleva al docs del ticket, donde quedan versionados con la respuesta.
human_review_file() { printf '%s/reviews/%s/review-%s.md' "$(relay_state_dir)" "$1" "$2"; }

# loop_review_src <T> <R> → el review de esa ronda: el del docs del ticket, o el generado.
loop_review_src() {
  local f
  f=$(review_file "$TK_DOCS" "$1" "$2")
  if [[ -n $TK_DOCS && -f $f ]]; then printf '%s' "$f"; else human_review_file "$1" "$2"; fi
}

# loop_stage_review <T> <R> — antes del fix: copia el review generado al docs del ticket.
loop_stage_review() {
  local src dst
  src=$(human_review_file "$1" "$2")
  dst=$(review_file "$TK_DOCS" "$1" "$2")
  [[ -f $src && ! -f $dst ]] || return 0
  mkdir -p "${dst%/*}"
  cp "$src" "$dst"
}

# loop_poll_other — ticket en waiting-review: mira los reviews de la persona en GitHub.
# Pidió cambios (después del último ciclo) → fix; aprobó la punta de cada PR → merge; si no, espera.
loop_poll_other() {
  local t=$LT who seen i view oid revs last lst lat merged=0 approved=0 n=${#LP_REPO[@]}
  local -a changed=()
  who=$(rstate_get "$t" .reviewer)
  seen=$(rstate_get "$t" .seen_at)
  if [[ -z $who ]]; then
    need_input "El review no tiene una persona asignada (relay pr --reviewer <alias>)." merge
    return 0
  fi
  for i in "${!LP_REPO[@]}"; do
    view=$(gh_pr_view "${LP_SLUG[$i]}" "${LP_NUM[$i]}") || { loop_log "no pude leer ${LP_REPO[$i]}#${LP_NUM[$i]}"; return 0; }
    case $(jq -r .state <<<"$view") in
      MERGED) merged=$((merged + 1)); continue ;;
      CLOSED) need_input "El PR ${LP_REPO[$i]}#${LP_NUM[$i]} se cerró sin mergear." merge; return 0 ;;
    esac
    oid=$(jq -r '.headRefOid // empty' <<<"$view")
    revs=$(gh_pr_reviews "${LP_SLUG[$i]}" "${LP_NUM[$i]}") || { loop_log "no pude leer los reviews de ${LP_REPO[$i]}#${LP_NUM[$i]}"; return 0; }
    last=$(jq -c --arg u "$who" '[.[] | select((.login | ascii_downcase) == ($u | ascii_downcase)
      and (.state == "APPROVED" or .state == "CHANGES_REQUESTED"))] | sort_by(.submitted_at) | last // empty' <<<"$revs")
    [[ -n $last ]] || continue
    lst=$(jq -r .state <<<"$last")
    lat=$(jq -r .submitted_at <<<"$last")
    if [[ $lst == CHANGES_REQUESTED && $lat > $seen ]]; then
      changed+=("$i")
    elif [[ $lst == APPROVED && -n $oid && $(jq -r .commit_id <<<"$last") == "$oid" ]]; then
      approved=$((approved + 1))
    fi
  done
  if ((merged == n)); then
    loop_check_merged
  elif ((${#changed[@]})); then
    loop_human_changes "${changed[@]}"
  elif ((approved + merged == n)); then
    local -a open=()
    for i in "${!LP_REPO[@]}"; do open+=("$i"); done
    loop_human_approval "${open[@]}"
  fi
}

# loop_human_review <ronda> <tag> <veredicto> <estados> <índice-de-PR…> — escribe el review de
# relay con los comentarios de la persona desde el último ciclo (cuerpo de cada review en esos
# estados y sus comentarios en el código), uno por hallazgo con ese tag. Deja en HR_K la
# cantidad de hallazgos y en HR_SEEN la fecha del review más nuevo procesado.
HR_K=0 HR_SEEN=''
loop_human_review() {
  local r=$1 tag=$2 verdict=$3 states=$4 t=$LT who seen f i pr revs rv cm id max
  shift 4
  who=$(rstate_get "$t" .reviewer)
  seen=$(rstate_get "$t" .seen_at)
  max=$(rstate_get "$t" .max)
  HR_K=0 HR_SEEN=$seen
  f=$(human_review_file "$t" "$r")
  mkdir -p "${f%/*}"
  {
    printf '<!-- relay-review round=%s verdict=%s -->\n' "$r" "$verdict"
    if [[ $verdict == LGTM ]]; then
      printf '## Aprobado por @%s · notas para seguimiento\n\n' "$who"
      printf 'Lo escribió una persona en GitHub al aprobar; relay pasó cada comentario a un hallazgo.\n\n'
    else
      printf '## Review de @%s · ronda %s/%s\n\n' "$who" "$r" "$max"
      printf 'Lo escribió una persona en GitHub; relay pasó cada comentario a un hallazgo.\n\n'
    fi
    for i in "$@"; do
      pr="${LP_REPO[$i]}#${LP_NUM[$i]}"
      revs=$(gh_pr_reviews "${LP_SLUG[$i]}" "${LP_NUM[$i]}") || continue
      while IFS= read -r rv; do
        if [[ $(jq -r .submitted_at <<<"$rv") > $HR_SEEN ]]; then HR_SEEN=$(jq -r .submitted_at <<<"$rv"); fi
        if [[ -n $(jq -r '.body | gsub("<!--.*?-->"; "") | gsub("\\s"; "")' <<<"$rv") ]]; then
          HR_K=$((HR_K + 1))
          # shellcheck disable=SC2016 # backticks de markdown
          printf -- '- [%s] R%s-%s `%s` — %s ([review](%s))\n' "$tag" "$r" "$HR_K" "$pr" \
            "$(jq -r .body <<<"$rv" | human_oneline)" "$(jq -r .url <<<"$rv")"
        fi
        id=$(jq -r .id <<<"$rv")
        while IFS= read -r cm; do
          HR_K=$((HR_K + 1))
          # shellcheck disable=SC2016 # backticks de markdown
          printf -- '- [%s] R%s-%s `%s` `%s:%s` — %s ([comentario](%s))\n' "$tag" "$r" "$HR_K" "$pr" \
            "$(jq -r .path <<<"$cm")" "$(jq -r '.line // "?"' <<<"$cm")" \
            "$(jq -r .body <<<"$cm" | human_oneline)" "$(jq -r .url <<<"$cm")"
        done < <(gh_review_comments "${LP_SLUG[$i]}" "${LP_NUM[$i]}" "$id" | jq -c '.[]')
      done < <(jq -c --arg u "$who" --arg s "$seen" --arg st "$states" '.[] | select((.login | ascii_downcase) == ($u | ascii_downcase)
        and .submitted_at > $s and (.state as $x | $st | split(" ") | index($x)))' <<<"$revs")
    done
    if ((HR_K == 0)) && [[ $verdict != LGTM ]]; then
      HR_K=1
      printf -- '- [%s] R%s-1 — @%s pidió cambios sin comentarios: no hay nada concreto que corregir.\n' "$tag" "$r" "$who"
    fi
  } >"$f"
  if ((HR_K == 0)); then rm -f "$f"; fi
}

# loop_human_changes <índice-de-PR…> — pidió cambios: cada comentario es un [MAJOR] y se encola el fix.
loop_human_changes() {
  local t=$LT who r max id
  who=$(rstate_get "$t" .reviewer)
  r=$(rstate_get "$t" .round)
  r=$((${r:-0} + 1))
  max=$(rstate_get "$t" .max)
  loop_human_review "$r" MAJOR CHANGES "CHANGES_REQUESTED COMMENTED" "$@"
  # shellcheck disable=SC2016
  rstate_update "$t" '.round = ($r | tonumber) | .seen_at = $s | .verdict = "CHANGES"' --arg r "$r" --arg s "$HR_SEEN"
  if ((r > max)); then
    need_input "@$who pidió cambios otra vez (ronda $r; el máximo es $max rondas de correcciones)." fix "$r"
    return 0
  fi
  # shellcheck disable=SC2016
  rstate_update "$t" '.status = "reviewing"'
  loop_labels +relay:reviewing -relay:waiting-review
  id=$(loop_enqueue fix "$r")
  loop_log "@$who pidió cambios ($HR_K comentario(s)): encolado el fix de la ronda $r: $id"
  lnotify info "👀 @$who pidió cambios ($HR_K comentario(s)): arranco las correcciones (ronda $r/$max)"
}

# loop_human_approval <índice-de-PR…> — aprobó: lo que escribió al aprobar (y en comentarios
# desde el último ciclo) son [MINOR] pendientes → followup después del merge, como un LGTM
# con MINORs en modo self.
loop_human_approval() {
  local t=$LT who r msg
  local -a ids=()
  who=$(rstate_get "$t" .reviewer)
  r=$(rstate_get "$t" .round)
  r=$((${r:-0} + 1))
  loop_human_review "$r" MINOR LGTM "APPROVED COMMENTED" "$@"
  if ((HR_K > 0)); then
    mapfile -t ids < <(review_ids "$(human_review_file "$t" "$r")" MINOR)
    # shellcheck disable=SC2016
    rstate_update "$t" '.round = ($r | tonumber) | .seen_at = $s | .verdict = "LGTM"' --arg r "$r" --arg s "$HR_SEEN"
    msg="👍 @$who aprobó con $HR_K nota(s) para seguimiento: mergeando"
  else
    msg="👍 @$who aprobó: mergeando"
  fi
  loop_log "@$who aprobó todos los PRs ($HR_K nota(s))"
  lnotify info "$msg"
  loop_labels -relay:waiting-review
  loop_merge "${ids[@]}"
}

# stdin → una línea (sin comentarios HTML, saltos ni espacios repetidos), hasta 600 caracteres
human_oneline() {
  local s
  s=$(tr '\r\n\t' '   ' | sed -E 's/<!--([^-]|-[^-]|--[^>])*-->//g; s/ +/ /g; s/^ //; s/ $//')
  if ((${#s} > 600)); then s="${s:0:600}…"; fi
  printf '%s' "$s"
}

# --- merge (§13.5) ---------------------------------------------------------------------------

# loop_merge [id-pendiente…] — mergea los PRs de código; los pendientes van a followup.
loop_merge() {
  local t=$LT method i view state mss out head pend
  method=$(cfg MERGE_METHOD)
  [[ $method =~ ^(squash|merge|rebase)$ ]] || { need_input "MERGE_METHOD inválido: $method" merge; return 0; }
  pend=$(printf '%s\n' "$@" | jq -Rsc 'split("\n") | map(select(. != ""))')
  # shellcheck disable=SC2016
  rstate_update "$t" '.status = "merging" | .pending = $p' --argjson p "$pend"
  for i in "${!LP_REPO[@]}"; do
    local pr="${LP_REPO[$i]}#${LP_NUM[$i]}"
    view=$(gh_pr_view "${LP_SLUG[$i]}" "${LP_NUM[$i]}") || { need_input "No pude leer el PR $pr." merge; return 0; }
    state=$(jq -r .state <<<"$view")
    mss=$(jq -r '.mergeStateStatus // "UNKNOWN"' <<<"$view")
    case $state in
      MERGED) continue ;;
      CLOSED) need_input "El PR $pr está cerrado sin mergear." merge; return 0 ;;
    esac
    git_fetch "$WS_ROOT/${LP_REPO[$i]}" || true
    head=$(g "$WS_ROOT/${LP_REPO[$i]}" rev-parse -q --verify "origin/$(rstate_get "$t" .branch)" 2>/dev/null || true)
    # shellcheck disable=SC2016
    rstate_update "$t" '.heads[$r] = $h' --arg r "${LP_REPO[$i]}" --arg h "$head"
    case $mss in
      DIRTY) need_input "El PR $pr tiene conflictos con $(cfg BASE_BRANCH): resolvelos en la rama y después relay review $t merge." merge; return 0 ;;
      CLEAN | UNSTABLE | HAS_HOOKS) out=$(gh_pr_merge "${LP_SLUG[$i]}" "${LP_NUM[$i]}" "$method") ;;
      *) out=$(gh_pr_merge "${LP_SLUG[$i]}" "${LP_NUM[$i]}" "$method" auto) ||
        out=$(gh_pr_merge "${LP_SLUG[$i]}" "${LP_NUM[$i]}" "$method") ;;
    esac || { need_input "gh no pudo mergear $pr: $(tail -n 1 <<<"$out")" merge; return 0; }
    loop_log "$pr: merge pedido ($method, estado $mss)"
  done
  loop_check_merged
}

# ¿Ya se mergearon todos? Si alguno quedó en auto-merge esperando checks, lo retoma `poll`.
loop_check_merged() {
  local i st all=1 t=$LT
  for i in "${!LP_REPO[@]}"; do
    st=$(gh_pr_view "${LP_SLUG[$i]}" "${LP_NUM[$i]}" | jq -r '.state // empty')
    case $st in
      MERGED) ;;
      CLOSED) need_input "El PR ${LP_REPO[$i]}#${LP_NUM[$i]} se cerró sin mergear." merge; return 0 ;;
      *) all=0 ;;
    esac
  done
  if ((!all)); then
    if [[ $(rstate_get "$t" .waiting) != true ]]; then
      # shellcheck disable=SC2016
      rstate_update "$t" '.status = "merging" | .waiting = true'
      loop_labels +relay:merging -relay:reviewing
      loop_log "auto-merge activado: esperando los checks requeridos"
      lnotify info "⏳ aprobado; auto-merge activado, esperando checks"
    fi
    return 0
  fi
  loop_labels -relay:merging -relay:reviewing -relay:need-input -relay:waiting-review
  loop_log "PRs de código mergeados"
  loop_after_code_merged
}

loop_after_code_merged() {
  local t=$LT n tracker done_st
  n=$(rstate_get "$t" '.pending | length')
  tracker=$(cfg TRACKER)
  done_st=$(cfg TRACKER_DONE_STATUS)
  if ((${n:-0} > 0)) || [[ $tracker != none && -n $done_st ]]; then
    # shellcheck disable=SC2016
    rstate_update "$t" '.status = "followup"'
    loop_log "encolado followup (${n:-0} pendiente(s)): $(loop_enqueue followup "$(rstate_get "$t" .round)")"
    return 0
  fi
  loop_finish
}

# Cierre: docs a la base, limpieza de worktrees y aviso.
loop_finish() {
  local t=$LT out links
  if ! out=$(loop_docs_merge 2>&1); then
    need_input "No pude mergear la rama de docs a $(cfg BASE_BRANCH): $(tail -n 1 <<<"$out")" docs
    return 0
  fi
  loop_log "docs: ${out:-ok}"
  loop_cleanup
  # shellcheck disable=SC2016
  rstate_update "$t" '.status = "merged" | .reason = ""'
  links=$(loop_links | cut -d' ' -f2 | paste -sd' ' -)
  loop_log "mergeado: $links"
  lnotify info "✅ mergeado: $links (docs incluidos)"
}

# loop_docs_merge — mergea la rama de docs del ticket a la base desde un worktree temporal
# (no toca el checkout del clon, que puede estar en uso). Borra la rama de docs en origin.
loop_docs_merge() {
  local branch base tmp try
  branch=$(rstate_get "$LT" .branch)
  base=$(cfg BASE_BRANCH)
  git_fetch_or_die "$WS_DOCS"
  if ! git_remote_branch_exists "$WS_DOCS" "$branch"; then echo "la rama ya no está en origin"; return 0; fi
  tmp="$WS_ROOT/.worktrees/.merge-$LT"
  for try in 1 2; do
    g "$WS_DOCS" worktree remove --force "$tmp" >/dev/null 2>&1 || rm -rf "$tmp"
    g "$WS_DOCS" worktree prune
    if ! g "$WS_DOCS" merge-base --is-ancestor "origin/$branch" "origin/$base"; then
      g "$WS_DOCS" worktree add -q --detach "$tmp" "origin/$base"
      if ! g "$tmp" -c commit.gpgsign=false merge -q --no-ff --no-edit -m "docs($LT): merge de $branch" "origin/$branch" >/dev/null; then
        g "$tmp" merge --abort 2>/dev/null || true
        g "$WS_DOCS" worktree remove --force "$tmp" >/dev/null 2>&1 || true
        echo "conflicto al mergear $branch en $base" >&2
        return 1
      fi
      if ! _git_push_quiet "$tmp" origin "HEAD:refs/heads/$base"; then
        ((try == 1)) || { echo "no pude pushear $base" >&2; return 1; }
        git_fetch_or_die "$WS_DOCS"
        continue
      fi
      g "$WS_DOCS" worktree remove --force "$tmp" >/dev/null 2>&1 || true
    fi
    _git_push_quiet "$WS_DOCS" origin --delete "$branch" || true
    g "$WS_DOCS" fetch -q --prune origin 2>/dev/null || true
    echo "$branch mergeada en $base"
    return 0
  done
}

# loop_cleanup — borra el directorio del ticket: cada worktree limpio y su rama local, si su
# trabajo ya está en origin (base, o la punta que se mergeó). Lo dudoso queda, con aviso.
loop_cleanup() {
  local tdir="$WS_ROOT/.worktrees/$LT" wt name main tip branch base safe
  [[ -d $tdir ]] || return 0
  base=$(cfg BASE_BRANCH)
  branch=$(rstate_get "$LT" .branch)
  for wt in "$tdir"/*/; do
    wt=${wt%/}
    [[ -d $wt ]] || continue
    name=$(basename "$wt")
    if [[ $name == "$WS_DOCS_NAME" ]]; then main=$WS_DOCS; else main=$WS_ROOT/$name; fi
    if ! git_is_clean "$wt"; then loop_log "$name: quedan cambios sin commitear en $wt; no lo borro"; continue; fi
    tip=$(g "$wt" rev-parse HEAD)
    safe=0
    if g "$main" merge-base --is-ancestor "$tip" "origin/$base" 2>/dev/null; then safe=1; fi
    if [[ $tip == "$(rstate_get "$LT" ".heads[\"$name\"]")" ]]; then safe=1; fi
    if ((!safe)); then loop_log "$name: la rama local tiene commits que no están en origin; dejo $wt"; continue; fi
    g "$main" worktree remove "$wt" || { loop_log "$name: no pude quitar el worktree"; continue; }
    g "$main" branch -q -D "$branch" 2>/dev/null || true
  done
  rmdir "$tdir" 2>/dev/null && loop_log "directorio del ticket borrado" || true
}

# --- prompts de los jobs del loop -----------------------------------------------------------

# loop_prompt_vars <array-destino> — pares CLAVE valor para los prompts review/fix/followup
# (JOB y el ticket ubicado con ticket_locate).
loop_prompt_vars() {
  local -n _v=$1
  local t=${JOB[TICKET]} r=${JOB[ROUND]:-1} pair repo n slug prs='' prev='' vc='' dir alias cmd level i
  local max pending transition tracker done_st
  local -a pairs=()
  level=$(cfg VALIDATION_LEVEL)
  IFS=',' read -ra pairs <<<"${JOB[PR]:-}"
  for pair in "${pairs[@]}"; do
    repo=${pair%%:*} n=${pair#*:}
    slug=$(gh_repo_slug "$WS_ROOT/$repo" 2>/dev/null || echo '?')
    prs+="  - $repo #$n — https://github.com/$slug/pull/$n"$'\n'
  done
  for ((i = 1; i < r; i++)); do
    if [[ -f $(review_file "$TK_DOCS" "$t" "$i") ]]; then prev+="  - $(review_file "$TK_DOCS" "$t" "$i")"$'\n'; fi
    if [[ -f $(fix_file "$TK_DOCS" "$t" "$i") ]]; then prev+="  - $(fix_file "$TK_DOCS" "$t" "$i")"$'\n'; fi
  done
  for dir in "${TK_CODE_DIRS[@]}"; do
    repo=$(basename "$dir")
    alias=${WS_REPO_ALIAS[$repo]:-$repo}
    cmd=$(cfg "VALIDATE_${level^^}_$alias")
    [[ -n $cmd ]] || cmd=$(cfg "VALIDATE_${level^^}")
    vc+="  - $repo: ${cmd:-(no hay comando configurado: usá los tests y el lint del repo)}"$'\n'
  done
  prev=${prev%$'\n'}
  max=$(rstate_get "$t" .max)
  pending=$(rstate_get "$t" '.pending | join(", ")')
  tracker=$(cfg TRACKER)
  done_st=$(cfg TRACKER_DONE_STATUS)
  if [[ $tracker != none && -n $done_st ]]; then
    transition="Transicioná $t en $tracker al estado \"$done_st\" (los PRs ya están mergeados)."
  else
    transition="No cambies el estado de $t en el tracker."
  fi
  _v=(ROUND "$r" MAX_ROUNDS "${max:-$(cfg MAX_REVIEW_ROUNDS)}" BASE_BRANCH "$(cfg BASE_BRANCH)"
    PR_LIST "${prs%$'\n'}" PREV_REVIEWS "${prev:-  (ninguna)}" VALIDATE_CMDS "${vc%$'\n'}"
    REVIEW_FILE "$(review_file "$TK_DOCS" "$t" "$r")" FIX_FILE "$(fix_file "$TK_DOCS" "$t" "$r")"
    FOLLOWUPS_FILE "$(followups_file "$TK_DOCS" "$t")" PENDING "${pending:-(ninguno)}"
    TRACKER "$tracker" TRACKER_PROJECT "$(cfg TRACKER_PROJECT)" TRANSITION "$transition"
    DOCS_DIR "$TK_DOCS" TICKET_PREFIX "${t%-*}")
}
