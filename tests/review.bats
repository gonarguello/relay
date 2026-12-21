#!/usr/bin/env bats
# relay pr y el review loop (§10.11, §13): formato de review/fix, PRs con gh falso, rondas,
# need-input, merge de código y de docs, followup y limpieza. El "nodo remoto" corre acá con
# su propio WORKSPACES_ROOT (remote.env) y hc falso separado.

load helpers

setup() {
  setup_env
  setup_fakes
  make_workspace
  unset RELAY_NO_GH
  export RELAY_GH_BIN=$RELAY_HOME/tests/fakes/gh RELAY_GH_ANY_HOST=1
  export FAKE_GH_DIR=$TEST_ROOT/fakegh FAKE_GH_REMOTES=$REMOTES
  export RELAY_REMOTE_MACHINE=iris RELAY_NO_DRAIN=1
  export RELAY_DEFAULT_REVIEWER_AGENT=claude RELAY_DEFAULT_FIXER_AGENT=claude RELAY_DEFAULT_TRACKER_AGENT=claude
  export RELAY_CLOSE_GRACE_POLLS=1
  RWSR=$TEST_ROOT/remote
  RHC=$TEST_ROOT/fakehc-remote
  mkdir -p "$RHC"
  printf 'RELAY_NODE=remote\nRELAY_WORKSPACES_ROOT=%s\nFAKE_HC_DIR=%s\n' "$RWSR" "$RHC" >"$FAKE_HC_DIR/remote.env"
  W="$RELAY_HOME/bin/relay-worker"
  cd "$WS"
}

teardown() {
  for p in "$FAKE_HC_DIR"/terms/*.pid "$RHC"/terms/*.pid; do [[ -f $p ]] && kill "$(cat "$p")" 2>/dev/null || true; done
}

remote() { env RELAY_NODE=remote RELAY_WORKSPACES_ROOT="$RWSR" FAKE_HC_DIR="$RHC" "$@"; }
libs() {
  source "$RELAY_HOME/lib/common.sh"
  source "$RELAY_HOME/lib/config.sh"
  source "$RELAY_HOME/lib/review.sh"
}
pr_json() { cat "$FAKE_GH_DIR/prs/local__$1/$2.json"; }
labels_of() { pr_json "$1" "$2" | jq -r '[.labels[].name] | sort | join(",")'; }
comments_of() { cat "$FAKE_GH_DIR"/comments/local__"$1"-"$2"-*.md 2>/dev/null; }
rstate() { jq -r "$1" "$RELAY_STATE_DIR/reviews/ACME-1.json"; }
next_job() { ls "$RELAY_STATE_DIR"/queue/pending/*.job 2>/dev/null | head -1; }
show() { git --git-dir="$REMOTES/$1.git" show "$2:$3"; }

# gh_review <repo> <n> <login> <estado> <body> [comentarios-json] [commit] — una persona revisa
# el PR en GitHub (default: sobre la punta actual de la rama). Fechas crecientes en 2099.
gh_review() {
  local f=$FAKE_GH_DIR/prs/local__$1/$2.json oid k
  oid=${7:-$(git --git-dir="$REMOTES/$1.git" rev-parse "refs/heads/$(jq -r .headRefName "$f")")}
  k=$(($(cat "$FAKE_GH_DIR/review-counter" 2>/dev/null || echo 0) + 1))
  echo "$k" >"$FAKE_GH_DIR/review-counter"
  jq --argjson id "$((100 + k))" --arg u "$3" --arg s "$4" --arg b "$5" --argjson c "${6:-[]}" --arg o "$oid" \
    --arg at "$(printf '2099-01-01T00:%02d:00Z' "$k")" \
    '.reviews += [{id: $id, user: {login: $u}, state: $s, submitted_at: $at, commit_id: $o, body: $b,
       html_url: "https://github.com/r/\($id)", comments: $c}]' "$f" >"$f.tmp" && mv "$f.tmp" "$f"
}

# Ticket implementado en la Mac: rama en docs y api con un commit, listo para PR.
implemented() {
  "$RELAY" init ACME-1 "${@:-api}" 2>/dev/null
  sed -i.bak 's/^# ACME-1 — <título>$/# ACME-1 — Total con impuestos/' "$WS/acme-docs/tickets/ACME-1/spec.md"
  rm -f "$WS/acme-docs/tickets/ACME-1/spec.md.bak"
  git -C "$WS/acme-docs" commit -q -am "docs(ACME-1): título"
  local r
  for r in "${@:-api}"; do
    echo "trabajo" >"$WS/acme-$r/work.txt"
    git -C "$WS/acme-$r" add work.txt
    git -C "$WS/acme-$r" commit -q -m "feat(ACME-1): trabajo en $r"
  done
}

# relay pr y después corre en el "remoto" cada job que el loop encole, hasta vaciar la cola.
run_loop() {
  local f n=0
  while f=$(next_job) && [[ -n $f ]]; do
    n=$((n + 1))
    ((n <= 10)) || { echo "demasiados jobs" >&2; return 1; }
    remote env FAKE_AGENT_MODE=loop "$W" run-job "$(remote "$W" claim)"
  done
}

# --- formato --------------------------------------------------------------------------------

@test "review_check y review_verdict: marcador, IDs, coherencia del veredicto" {
  libs
  f=$TEST_ROOT/r.md
  printf '<!-- relay-review round=1 verdict=CHANGES -->\n- [MAJOR] R1-1 `a:1` — x\n- [MINOR] R1-2 `b:2` — y\n' >"$f"
  review_check "$f" 1
  [ "$(review_verdict "$f")" = CHANGES ]
  [ "$(review_ids "$f" MINOR)" = R1-2 ]
  run review_check "$f" 2
  [[ $output == *"round=1 pero esta es la ronda 2"* ]]
  printf '<!-- relay-review round=1 verdict=LGTM -->\n- [MAJOR] R1-1 `a:1` — x\n' >"$f"
  run review_check "$f" 1
  [[ $output == *"no puede ser LGTM"* ]]
  [ "$(review_verdict "$f")" = CHANGES ] # los tags mandan
  printf '<!-- relay-review round=1 verdict=CHANGES -->\n- [MAJOR] R2-1 `a:1` — x\n' >"$f"
  run review_check "$f" 1
  [[ $output == *"no es de la ronda 1"* ]]
  printf '<!-- relay-review round=1 verdict=CHANGES -->\n- [MAJOR] R1-1 sin descripción\n- [major] R1-2 x\n' >"$f"
  run review_check "$f" 1
  [[ $output == *"mal formado"* ]]
  printf '<!-- relay-review round=1 verdict=CHANGES -->\n- [BLOCKER] R1-1 `a:1` — x\n' >"$f"
  run review_check "$f" 1
  [[ $output == *"tiene que ser BLOCKER"* ]]
  printf '<!-- relay-review round=1 verdict=LGTM -->\n## ok\n- [MINOR] R1-1 `a:1` — x\n' >"$f"
  review_check "$f" 1
  [ "$(review_verdict "$f")" = LGTM ]
  printf 'sin marcador\n' >"$f"
  run review_check "$f" 1
  [[ $output == *"falta el marcador"* ]]
}

@test "fix_check exige responder cada MAJOR y MINOR por ID" {
  libs
  rf=$TEST_ROOT/r.md ff=$TEST_ROOT/f.md
  printf '<!-- relay-review round=1 verdict=BLOCKER -->\n- [BLOCKER] R1-1 `a` — x\n- [MAJOR] R1-2 `a` — x\n- [MINOR] R1-3 `b` — y\n' >"$rf"
  printf '<!-- relay-fix round=1 -->\n- R1-2 Fixed (abc1234) — ok\n' >"$ff"
  run fix_check "$ff" "$rf" 1
  [[ $output == *"falta la respuesta a R1-3"* ]]
  printf "<!-- relay-fix round=1 -->\n- R1-2 Fixed (abc1234) — ok\n- R1-3 Won't fix: es de la API\n" >"$ff"
  fix_check "$ff" "$rf" 1
  printf -- '- R1-2 Fixed\n' >"$ff"
  run fix_check "$ff" "$rf" 1
  [[ $output == *"falta el marcador"* ]]
}

# --- relay pr -------------------------------------------------------------------------------

@test "pr: pushea, abre un PR por repo con trabajo, links cruzados, labels y ronda 1 en el remoto" {
  implemented api web
  run "$RELAY" pr ACME-1
  [ "$status" -eq 0 ]
  remote_has_branch acme-api feat/ACME-1
  remote_has_branch acme-docs feat/ACME-1
  a=$(pr_json acme-api 1) w=$(pr_json acme-web 2)
  [ "$(jq -r .title <<<"$a")" = "ACME-1: Total con impuestos" ]
  [ "$(jq -r .baseRefName <<<"$a")" = main ]
  [ "$(jq -r .headRefName <<<"$w")" = feat/ACME-1 ]
  for b in "$(jq -r .body <<<"$a")" "$(jq -r .body <<<"$w")"; do
    [[ $b == *"https://github.com/local/acme-api/pull/1"* && $b == *"https://github.com/local/acme-web/pull/2"* ]]
    [[ $b == *"## Criterios de aceptación"* && $b != *"created:"* ]]
    [[ $b == *"[ACME-1](https://acme.example/browse/ACME-1?a=1&b=2)"* ]]
  done
  [ "$(labels_of acme-api 1)" = "relay,relay:reviewing" ]
  [[ $output != *"no pude"* ]]
  [[ ${lines[-2]} == https://github.com/local/acme-api/pull/1 && ${lines[-1]} == https://github.com/local/acme-web/pull/2 ]]
  grep -q '^local/acme-api relay:need-input$' "$FAKE_GH_DIR/labels.log"
  [ "$(rstate .prs)" = "acme-api:1,acme-web:2" ]
  [ "$(rstate .status)" = reviewing ]
  [ "$(rstate .max)" = 2 ]
  f=$(next_job)
  grep -q '^TYPE="review"$' "$f"
  grep -q '^ROUND="1"$' "$f"
  grep -q '^PR="acme-api:1,acme-web:2"$' "$f"
  ! grep -q '^AGENT=' "$f"
}

@test "pr: reutiliza PRs abiertos; other pide review a la persona; rechaza lo que no corresponde" {
  implemented api
  "$RELAY" pr ACME-1 2>/dev/null
  rm "$RELAY_STATE_DIR"/queue/pending/*.job
  run "$RELAY" pr ACME-1 --reviewer juan
  [ "$status" -eq 0 ]
  [[ $output == *"PR existente: https://github.com/local/acme-api/pull/1"* ]]
  [ "$(cat "$FAKE_GH_DIR/counter")" = 1 ]
  [ "$(labels_of acme-api 1)" = "relay,relay:waiting-review" ]
  [ "$(pr_json acme-api 1 | jq -r '.reviewers[0]')" = juanperez-gh ]
  [ "$(rstate .status)" = waiting-review ]
  [ -z "$(next_job)" ]
  run "$RELAY" pr ACME-1 --reviewer nadie
  [[ $output == *"no está en team.conf"* ]]
  # cambios sin commitear
  echo x >>"$WS/acme-api/README.md"
  run "$RELAY" pr ACME-1 --self
  [[ $output == *"cambios sin commitear"* ]]
  git -C "$WS/acme-api" checkout -q README.md
  # WIP de otra máquina sin traer
  git -C "$WS/acme-api" push -q origin "feat/ACME-1:refs/heads/relay-wip/ACME-1" 2>/dev/null
  run "$RELAY" pr ACME-1 --self
  [[ $output == *"origin/relay-wip/ACME-1"* ]]
  git -C "$WS/acme-api" push -q origin --delete relay-wip/ACME-1 2>/dev/null
  # job del ticket en curso
  "$W" enqueue implement TICKET=ACME-1 WORKSPACE=acme >/dev/null
  run "$RELAY" pr ACME-1 --self
  [[ $output == *"tiene un job en iris"* ]]
}

@test "pr: sin commits de código no abre nada" {
  "$RELAY" init ACME-1 api 2>/dev/null
  run "$RELAY" pr ACME-1
  [ "$status" -ne 0 ]
  [[ $output == *"ningún repo de código tiene commits de ACME-1"* ]]
  [ ! -f "$FAKE_GH_DIR/counter" ]
}

# --- loop -----------------------------------------------------------------------------------

@test "loop: LGTM en la ronda 1 → merge de código, docs a main, limpieza y aviso" {
  implemented api
  "$RELAY" pr ACME-1 2>/dev/null
  run_loop
  [ "$(rstate .status)" = merged ]
  [ "$(pr_json acme-api 1 | jq -r .state)" = MERGED ]
  ! remote_has_branch acme-api feat/ACME-1
  # docs: la rama se mergeó a main con el review y se borró
  ! remote_has_branch acme-docs feat/ACME-1
  [[ $(show acme-docs main tickets/ACME-1/review/review-1.md) == *"verdict=LGTM"* ]]
  [[ $(git --git-dir="$REMOTES/acme-docs.git" log -1 --format=%s main) == "docs(ACME-1): merge de feat/ACME-1" ]]
  # el review se publicó en el PR y el reviewer no tocó código
  [[ $(comments_of acme-api 1) == *"relay-review round=1 verdict=LGTM"* ]]
  [ ! -s "$RHC/review.status" ]
  # limpieza del directorio del ticket en el remoto
  [ ! -d "$RWSR/acme/.worktrees/ACME-1" ]
  ! git -C "$RWSR/acme/acme-api" show-ref --verify -q refs/heads/feat/ACME-1
  grep -q '"text": "✅ mergeado' "$RELAY_STATE_DIR"/notify/*.json 2>/dev/null || true
  grep -q 'mergeado: https://github.com/local/acme-api/pull/1' "$RELAY_STATE_DIR/logs/relay.log"
}

@test "loop: CHANGES → fix → review 2 LGTM con MINOR → merge y followup con ticket nuevo" {
  implemented api
  export FAKE_REVIEW_1="CHANGES:MAJOR,MINOR" FAKE_REVIEW_2="LGTM:MINOR"
  "$RELAY" pr ACME-1 2>/dev/null
  run_loop
  [ "$(rstate .status)" = merged ]
  [ "$(rstate .round)" = 2 ]
  # el fix pusheó a la rama del PR antes del merge y respondió por ID
  [[ $(show acme-docs main tickets/ACME-1/review/fix-1.md) == *"- R1-1 Fixed ("* ]]
  [[ $(show acme-docs main tickets/ACME-1/review/fix-1.md) == *"- R1-2 Fixed ("* ]]
  c=$(comments_of acme-api 1)
  [[ $c == *"round=1 verdict=CHANGES"* && $c == *"relay-fix round=1"* && $c == *"round=2 verdict=LGTM"* ]]
  [[ $c == *"ACME-900 — pendientes del review"* ]]
  # followup: ticket nuevo en docs/main y el pendiente en el prompt
  [[ $(show acme-docs main tickets/ACME-900/spec.md) == *"seguimiento de ACME-1"* ]]
  grep -q 'Hallazgos pendientes: R2-1' "$RHC/followup.prompt"
  grep -q 'No cambies el estado de ACME-1' "$RHC/followup.prompt"
}

@test "loop: MAJOR en la última ronda → need-input; continue agrega una ronda y termina" {
  implemented api
  export FAKE_REVIEW_1="CHANGES:MAJOR" FAKE_REVIEW_2="CHANGES:MAJOR"
  "$RELAY" pr ACME-1 2>/dev/null
  run_loop
  [ "$(rstate .status)" = need-input ]
  [ "$(rstate .next.type)" = fix ]
  [ "$(rstate .next.round)" = 2 ]
  [ "$(labels_of acme-api 1)" = "relay,relay:need-input" ]
  ! grep -q "no pude cambiar los labels" "$RELAY_STATE_DIR"/jobs/*/log
  [[ $(comments_of acme-api 1) == *"relay review ACME-1 continue"* ]]
  [ "$(pr_json acme-api 1 | jq -r .state)" = OPEN ]
  jq -e 'select(.type == "need-input" and .ticket == "ACME-1")' "$RELAY_STATE_DIR"/notify/*.json >/dev/null ||
    grep -q 'need-input: Después de 2 ronda' "$RELAY_STATE_DIR/logs/relay.log"
  # el humano pide otra ronda desde la Mac
  export FAKE_REVIEW_3=LGTM
  run "$RELAY" review ACME-1 continue
  [ "$status" -eq 0 ]
  [ "$(rstate .max)" = 3 ]
  [ "$(labels_of acme-api 1)" = "relay,relay:reviewing" ]
  run_loop
  [ "$(rstate .status)" = merged ]
  [ "$(rstate .round)" = 3 ]
}

@test "loop: BLOCKER → need-input; merge del humano manda todo a followup" {
  implemented api
  export FAKE_REVIEW_1="BLOCKER:BLOCKER,MINOR"
  "$RELAY" pr ACME-1 2>/dev/null
  run_loop
  [ "$(rstate .status)" = need-input ]
  [[ $(rstate .reason) == *"[BLOCKER]"* ]]
  run "$RELAY" review ACME-1 merge
  [ "$status" -eq 0 ]
  [[ ${lines[-1]} == "ACME-1: PRs mergeados. Ahora creo los tickets de seguimiento con los 2 hallazgo(s) pendiente(s); te aviso al terminar." ]]
  [ "$(pr_json acme-api 1 | jq -r .state)" = MERGED ]
  run "$RELAY" review ACME-1 merge # segundo toque
  [ "$status" -ne 0 ]
  [[ $output == *"ACME-1 ya no espera una decisión: ya se mergeó y se están creando los tickets de seguimiento"* ]]
  [ "$(rstate '.pending | join(",")')" = "R1-1,R1-2" ]
  run_loop
  [ "$(rstate .status)" = merged ]
  grep -q 'Hallazgos pendientes: R1-1, R1-2' "$RHC/followup.prompt"
}

@test "loop: un fix que no responde los hallazgos frena con need-input; takeover lo suelta" {
  implemented api
  export FAKE_REVIEW_1="CHANGES:MAJOR" FAKE_FIX_SKIP=1
  "$RELAY" pr ACME-1 2>/dev/null
  run_loop
  [ "$(rstate .status)" = need-input ]
  [ "$(rstate .next.type)" = fix ]
  [[ $(rstate .reason) == *"fix de la ronda 1"* ]]
  run "$RELAY" review ACME-1 takeover
  [ "$status" -eq 0 ]
  [ "$(rstate .status)" = manual ]
  [ "$(labels_of acme-api 1)" = "relay,relay:manual" ]
  run "$RELAY" review ACME-1 continue
  [[ $output == *"ya no espera una decisión: lo sigue una persona a mano"* ]]
}

@test "loop: auto-merge esperando checks → poll lo termina cuando GitHub mergea" {
  implemented api
  export FAKE_GH_MSS=BLOCKED FAKE_GH_AUTO_WAIT=1
  "$RELAY" pr ACME-1 2>/dev/null
  run_loop
  [ "$(rstate .status)" = merging ]
  [ "$(pr_json acme-api 1 | jq -r .auto)" = true ]
  [[ $(labels_of acme-api 1) == *"relay:merging"* ]]
  remote "$W" poll
  [ "$(rstate .status)" = merging ]
  # GitHub mergea cuando pasan los checks
  f=$FAKE_GH_DIR/prs/local__acme-api/1.json
  jq '.state = "MERGED"' "$f" >"$f.tmp" && mv "$f.tmp" "$f"
  remote "$W" poll
  [ "$(rstate .status)" = merged ]
  ! remote_has_branch acme-docs feat/ACME-1
}

@test "loop: conflictos (DIRTY) → need-input; con el conflicto resuelto, continue mergea" {
  implemented api
  export FAKE_GH_MSS=DIRTY
  "$RELAY" pr ACME-1 2>/dev/null
  run_loop
  [ "$(rstate .status)" = need-input ]
  [[ $(rstate .reason) == *"tiene conflictos"* ]]
  [ "$(rstate .next.type)" = merge ]
  f=$FAKE_GH_DIR/prs/local__acme-api/1.json
  jq '.mergeStateStatus = "CLEAN"' "$f" >"$f.tmp" && mv "$f.tmp" "$f"
  run "$RELAY" review ACME-1 continue
  [ "$status" -eq 0 ]
  [ "$(rstate .status)" = merged ]
}

@test "finish en un review: no publica código y rechaza cambios en los repos" {
  implemented api
  "$RELAY" pr ACME-1 2>/dev/null
  f=$(remote "$W" claim)
  # el revisor "deja" un archivo en el repo: finish tiene que rechazarlo
  remote env FAKE_AGENT_MODE=exit "$W" run-job "$f" || true
  tdir=$RWSR/acme/.worktrees/ACME-1
  [ -d "$tdir/acme-api" ]
  echo basura >"$tdir/acme-api/tmp.txt"
  mkdir -p "$tdir/acme-docs/tickets/ACME-1/review"
  printf '<!-- relay-review round=1 verdict=LGTM -->\n' >"$tdir/acme-docs/tickets/ACME-1/review/review-1.md"
  cd "$tdir"
  run remote env RELAY_ROLE=review RELAY_ROUND=1 RELAY_TICKET=ACME-1 "$RELAY" finish ok
  [ "$status" -ne 0 ]
  [[ $output == *"en un review no se modifica código"* ]]
  rm "$tdir/acme-api/tmp.txt"
  run remote env RELAY_ROLE=review RELAY_ROUND=1 RELAY_TICKET=ACME-1 "$RELAY" finish ok
  [ "$status" -eq 0 ]
  [[ $(show acme-docs feat/ACME-1 tickets/ACME-1/review/review-1.md) == *"verdict=LGTM"* ]]
  [[ $(git --git-dir="$REMOTES/acme-docs.git" log -1 --format=%s feat/ACME-1) == "docs(ACME-1): review ronda 1 (LGTM)" ]]
}

# --- modo other (§13.3): review de una persona, detectado por poll ---------------------------

@test "other: la persona pide cambios → fix → se le pide review de nuevo → aprueba → merge" {
  export RELAY_TELEGRAM_BOT_TOKEN=1:x RELAY_TELEGRAM_CHAT_ID=42 # avisos a notify/ (sin bot)
  implemented api
  "$RELAY" pr ACME-1 --reviewer juan 2>/dev/null
  [ "$(rstate .status)" = waiting-review ]
  remote "$W" poll
  [ "$(rstate .status)" = waiting-review ]
  [ -z "$(next_job)" ]
  gh_review acme-api 1 juanperez-gh CHANGES_REQUESTED "Falta validar el total <!-- bot:v1 abc -->" \
    '[{"path":"src/total.sh","line":12,"body":"esto redondea mal\ncon negativos","html_url":"https://x/c1"},
      {"path":"src/iva.sh","line":null,"original_line":40,"body":"y esto","html_url":"https://x/c2"}]'
  remote "$W" poll
  [ "$(rstate .status)" = reviewing ]
  [ "$(rstate .round)" = 1 ]
  [ "$(labels_of acme-api 1)" = "relay,relay:reviewing" ]
  f=$(next_job)
  grep -q '^TYPE="fix"$' "$f"
  grep -q '^ROUND="1"$' "$f"
  hr=$RELAY_STATE_DIR/reviews/ACME-1/review-1.md
  grep -q '^- \[MAJOR\] R1-1 `acme-api#1` — Falta validar el total (\[review\](https://github.com/r/101))$' "$hr"
  grep -q '^- \[MAJOR\] R1-2 `acme-api#1` `src/total.sh:12` — esto redondea mal con negativos (\[comentario\](https://x/c1))$' "$hr"
  grep -q '^- \[MAJOR\] R1-3 `acme-api#1` `src/iva.sh:40` — y esto' "$hr"
  ! grep -q 'bot:v1' "$hr"
  jq -e 'select(.text | test("@juanperez-gh pidió cambios \\(3 comentario"))' "$RELAY_STATE_DIR"/notify/*.json >/dev/null
  # el fixer responde cada comentario; relay publica la respuesta y vuelve a pedir review
  run_loop
  [ "$(rstate .status)" = waiting-review ]
  [ "$(labels_of acme-api 1)" = "relay,relay:waiting-review" ]
  [[ $(comments_of acme-api 1) == *"relay-fix round=1"* ]]
  [ "$(pr_json acme-api 1 | jq '[.reviewers[] | select(. == "juanperez-gh")] | length')" = 2 ]
  [[ $(show acme-docs feat/ACME-1 tickets/ACME-1/review/review-1.md) == *"Review de @juanperez-gh"* ]]
  [[ $(show acme-docs feat/ACME-1 tickets/ACME-1/review/fix-1.md) == *"- R1-2 Fixed ("* ]]
  jq -e 'select(.text | test("le pido review de nuevo a @juanperez-gh"))' "$RELAY_STATE_DIR"/notify/*.json >/dev/null
  # el pedido de cambios ya procesado no dispara otro fix
  remote "$W" poll
  [ "$(rstate .status)" = waiting-review ]
  [ -z "$(next_job)" ]
  # aprueba (el login no distingue mayúsculas)
  gh_review acme-api 1 JuanPerez-GH APPROVED ""
  remote "$W" poll
  [ "$(rstate .status)" = merged ]
  [ "$(pr_json acme-api 1 | jq -r .state)" = MERGED ]
  [ "$(labels_of acme-api 1)" = relay ]
  [ -z "$(next_job)" ] # aprobó sin notas: no hay followup
  [[ $(show acme-docs main tickets/ACME-1/review/fix-1.md) == *"relay-fix round=1"* ]]
  ! remote_has_branch acme-docs feat/ACME-1
}

@test "other: solo cuenta la persona asignada; rondas agotadas → need-input; aprobación vieja no vale" {
  implemented api
  export RELAY_MAX_REVIEW_ROUNDS=1
  "$RELAY" pr ACME-1 --reviewer juan 2>/dev/null
  gh_review acme-api 1 otra-persona CHANGES_REQUESTED "no soy quien revisa"
  remote "$W" poll
  [ "$(rstate .status)" = waiting-review ]
  [ -z "$(next_job)" ]
  gh_review acme-api 1 juanperez-gh CHANGES_REQUESTED "cambiá X"
  remote "$W" poll
  run_loop
  [ "$(rstate .status)" = waiting-review ]
  old=$(git --git-dir="$REMOTES/acme-api.git" rev-parse refs/heads/feat/ACME-1~1)
  gh_review acme-api 1 juanperez-gh CHANGES_REQUESTED "y también Y"
  remote "$W" poll
  [ "$(rstate .status)" = need-input ]
  [ "$(rstate .round)" = 2 ]
  [ "$(rstate .next.type)" = fix ]
  [ "$(labels_of acme-api 1)" = "relay,relay:need-input" ]
  [ -z "$(next_job)" ]
  run "$RELAY" review ACME-1 continue
  [ "$status" -eq 0 ]
  [[ ${lines[-1]} == *"corrijo lo que pidió @juanperez-gh (ronda 2)"* ]]
  [ "$(rstate .max)" = 2 ]
  run_loop
  [ "$(rstate .status)" = waiting-review ]
  [[ $(show acme-docs feat/ACME-1 tickets/ACME-1/review/fix-2.md) == *"- R2-1 Fixed ("* ]]
  # una aprobación sobre una punta anterior al último fix no alcanza
  gh_review acme-api 1 juanperez-gh APPROVED "" '[]' "$old"
  remote "$W" poll
  [ "$(rstate .status)" = waiting-review ]
  # aprueba con una nota: pasa a pendiente (MINOR) y se crea un ticket de seguimiento
  gh_review acme-api 1 juanperez-gh APPROVED "dale; queda para después la notación científica <!-- bot -->"
  remote "$W" poll
  [ "$(rstate .status)" = followup ]
  [ "$(rstate .round)" = 3 ]
  [ "$(rstate '.pending | join(",")')" = R3-1 ]
  [ "$(labels_of acme-api 1)" = relay ]
  run_loop
  [ "$(rstate .status)" = merged ]
  grep -q 'Hallazgos pendientes: R3-1' "$RHC/followup.prompt"
  r3=$(show acme-docs main tickets/ACME-1/review/review-3.md)
  [[ $r3 == *"Aprobado por @juanperez-gh"* && $r3 == *"- [MINOR] R3-1 \`acme-api#1\` — dale; queda para después la notación científica ("* ]]
  [[ $(show acme-docs main tickets/ACME-900/spec.md) == *"seguimiento de ACME-1"* ]]
}

@test "other: si alguien mergea el PR a mano, poll cierra docs; si lo cierra, need-input" {
  implemented api
  "$RELAY" pr ACME-1 --reviewer juan 2>/dev/null
  f=$FAKE_GH_DIR/prs/local__acme-api/1.json
  jq '.state = "CLOSED"' "$f" >"$f.tmp" && mv "$f.tmp" "$f"
  remote "$W" poll
  [ "$(rstate .status)" = need-input ]
  [[ $(rstate .reason) == *"se cerró sin mergear"* ]]
  "$RELAY" pr ACME-1 --reviewer juan 2>/dev/null || true
  jq '.state = "MERGED"' "$f" >"$f.tmp" && mv "$f.tmp" "$f"
  "$W" review-start --mode other --max 2 --reviewer juanperez-gh TICKET=ACME-1 WORKSPACE=acme BRANCH=feat/ACME-1 \
    "DOCS_URL=$REMOTES/acme-docs.git" "PR=acme-api:1" >/dev/null
  remote "$W" poll
  [ "$(rstate .status)" = merged ]
  ! remote_has_branch acme-docs feat/ACME-1
}
