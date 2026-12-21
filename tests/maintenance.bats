#!/usr/bin/env bats
# F7: relay gc (rotación y retención), recover de jobs colgados, relay doctor, dispatch y sync
# desde el nodo remoto (y sus comandos del bot), limpieza de msgmap.json.

load helpers

setup() {
  setup_env
  setup_fakes
  export RELAY_NODE=remote RELAY_NO_DRAIN=1
  export RELAY_WORKSPACES_ROOT=$TEST_ROOT/remote
  mkdir -p "$RELAY_WORKSPACES_ROOT" "$RELAY_CONFIG_DIR"
  W="$RELAY_HOME/bin/relay-worker"
  B="$RELAY_HOME/bin/relay-bot"
  S=$RELAY_STATE_DIR
  mkdir -p "$S"/{queue/pending,queue/running,queue/done,jobs,reviews,handover,notify,logs,locks}
}

# ago <días> → fecha para touch -t
ago() {
  local e=$(($(date +%s) - $1 * 86400))
  date -r "$e" +%Y%m%d%H%M 2>/dev/null || date -d "@$e" +%Y%m%d%H%M
}

# mkjob <id-sufijo> <ticket> <done|running|pending> <días>
mkjob() {
  local id="j20261001T00000$1Z-000$1" t=$2 st=$3 days=$4 d
  d=$S/jobs/$id
  mkdir -p "$d"
  printf 'JOB_ID="%s"\nTYPE="implement"\nTICKET="%s"\nWORKSPACE="acme"\n' "$id" "$t" >"$S/queue/$st/$id.job"
  echo log >"$d/log"
  if [[ $st == done ]]; then echo finished >"$d/result"; fi
  touch -t "$(ago "$days")" "$d/log" "$S/queue/$st/$id.job" "$d"
  if [[ -f $d/result ]]; then touch -t "$(ago "$days")" "$d/result"; fi
  printf '%s' "$id"
}

mkreview() { # <ticket> <estado> <días>
  printf '{"ticket":"%s","status":"%s","reviewer":"ana-dev"}\n' "$1" "$2" >"$S/reviews/$1.json"
  touch -t "$(ago "$3")" "$S/reviews/$1.json"
}

@test "gc: borra jobs, reviews cerrados y handovers viejos; conserva lo que todavía sirve" {
  a1=$(mkjob 1 ACME-1 done 40)
  a2=$(mkjob 2 ACME-1 done 40)          # el último de ACME-1: se queda
  b1=$(mkjob 3 ACME-2 done 40)          # review abierto: se queda
  mkreview ACME-2 waiting-review 40
  c1=$(mkjob 4 ACME-3 done 40)          # ACME-3 tiene un job corriendo: se queda
  c2=$(mkjob 5 ACME-3 running 40)
  d1=$(mkjob 6 ACME-4 done 5)           # reciente: se queda
  d2=$(mkjob 7 ACME-4 done 1)
  mkreview ACME-5 merged 40
  mkdir -p "$S/reviews/ACME-5" && touch "$S/locks/review-ACME-5.lock"
  mkreview ACME-6 merged 2
  touch -t "$(ago 40)" "$S/handover/ACME-1.done"
  touch -t "$(ago 40)" "$S/notify/viejo.json"
  touch "$S/notify/nuevo.json"

  run "$RELAY" gc --dry-run
  [ "$status" -eq 0 ]
  [[ $output == *"se borraría: job $a1 (ACME-1)"* ]]
  [ -d "$S/jobs/$a1" ]

  run "$RELAY" gc
  [ "$status" -eq 0 ]
  [[ $output == *"borrado: job $a1 (ACME-1)"* ]]
  [[ $output == *"borrado: review ACME-5 (merged)"* ]]
  [ ! -e "$S/jobs/$a1" ] && [ ! -e "$S/queue/done/$a1.job" ]
  for id in "$a2" "$b1" "$c1" "$c2" "$d1" "$d2"; do [ -d "$S/jobs/$id" ]; done
  [ ! -e "$S/reviews/ACME-5.json" ] && [ ! -e "$S/reviews/ACME-5" ] && [ ! -e "$S/locks/review-ACME-5.lock" ]
  [ -f "$S/reviews/ACME-6.json" ] && [ -f "$S/reviews/ACME-2.json" ]
  [ ! -e "$S/handover/ACME-1.done" ] && [ ! -e "$S/notify/viejo.json" ] && [ -f "$S/notify/nuevo.json" ]
  [ -f "$S/gc.stamp" ]
  run "$RELAY" gc
  [[ $output == *"nada para limpiar"* ]]
}

@test "gc: rota relay.log al pasar LOG_MAX_KB y conserva LOG_KEEP rotaciones" {
  export RELAY_LOG_MAX_KB=1 RELAY_LOG_KEEP=2
  for i in 1 2 3; do
    head -c 3000 /dev/zero | tr '\0' x >"$S/logs/relay.log"
    run "$RELAY" gc
    [[ $output == *"rotado: relay.log (2 KB)"* ]]
  done
  [ -f "$S/logs/relay.log.1" ] && [ -f "$S/logs/relay.log.2" ] && [ ! -e "$S/logs/relay.log.3" ]
  # lo que relay escribió después de rotar va a un relay.log nuevo
  [ "$(wc -c <"$S/logs/relay.log")" -lt 1024 ]
}

@test "poll corre gc una vez por día" {
  a1=$(mkjob 1 ACME-1 done 40)
  mkjob 2 ACME-1 done 40 >/dev/null
  run "$W" poll
  [ "$status" -eq 0 ]
  [ ! -e "$S/jobs/$a1" ]
  grep -q "gc: borrado: job $a1" "$S/logs/relay.log"
  b1=$(mkjob 3 ACME-1 done 40)
  mkjob 4 ACME-1 done 40 >/dev/null
  "$W" poll
  [ -d "$S/jobs/$b1" ]   # la última limpieza fue hace menos de un día
}

@test "recover cierra los jobs cuyo worker murió; respeta los vivos y los que no lo registraron" {
  dead=$(mkjob 1 ACME-1 running 0)
  echo "999999 Thu Jan  1 00:00:00 2026" >"$S/jobs/$dead/runner"
  fin=$(mkjob 2 ACME-2 running 0)
  echo "999999 Thu Jan  1 00:00:00 2026" >"$S/jobs/$fin/runner"
  echo finished >"$S/jobs/$fin/status"       # el agente llegó a hacer relay finish
  sleep 30 &
  p=$!
  alive=$(mkjob 3 ACME-3 running 0)
  (source "$RELAY_HOME/lib/common.sh"; proc_id "$p") >"$S/jobs/$alive/runner"
  unknown=$(mkjob 4 ACME-4 running 0)
  canc=$(mkjob 5 ACME-5 running 0)
  echo "999999 x" >"$S/jobs/$canc/runner"

  run "$W" cancel "$canc"
  [ "$status" -eq 0 ]
  [[ $output == *"su worker ya no existía"* ]]
  [ -f "$S/queue/done/$canc.job" ]

  run "$W" recover
  [ "$status" -eq 0 ]
  [[ $output == *"2 job(s) colgado(s) cerrado(s)"* ]]
  [ -f "$S/queue/done/$dead.job" ] && [ "$(cat "$S/jobs/$dead/result")" = failed ]
  grep -q "relay resume ACME-1" "$S/jobs/$dead/summary"
  [ "$(cat "$S/jobs/$fin/result")" = finished ]
  [ -f "$S/queue/running/$alive.job" ] && [ -f "$S/queue/running/$unknown.job" ]
  kill "$p"
}

@test "un job registra su worker; mientras corre no es un job colgado" {
  make_workspace
  ready_ticket ACME-1
  id=$("$W" enqueue implement TICKET=ACME-1 WORKSPACE=acme BRANCH=feat/ACME-1 AGENT=claude \
    DOCS_URL="$REMOTES/acme-docs.git" REPO_URLS="$(repo_urls)")
  "$W" run-slot 1
  [ -s "$S/jobs/$id/runner" ]
  [ "$(cat "$S/jobs/$id/result")" = finished ]
  for p in "$FAKE_HC_DIR"/terms/*.pid; do [[ -f $p ]] && kill "$(cat "$p")" 2>/dev/null || true; done
}

@test "doctor: informa problemas y avisos, y sale con 1 si hay problemas" {
  export RELAY_SYSTEMCTL_BIN=$TEST_ROOT/no-systemctl RELAY_CURL_BIN=$RELAY_HOME/tests/fakes/curl
  export FAKE_TG_DIR=$TEST_ROOT/faketg RELAY_DEFAULT_REVIEWER_AGENT=claude
  mkdir -p "$FAKE_TG_DIR"
  printf 'NODE=remote\nTELEGRAM_BOT_TOKEN=123:abc_DEF\nTELEGRAM_CHAT_ID=42\n' >"$RELAY_CONFIG_DIR/machine.conf"
  chmod 644 "$RELAY_CONFIG_DIR/machine.conf"
  dead=$(mkjob 1 ACME-1 running 0)
  echo "999999 x" >"$S/jobs/$dead/runner"
  mkjob 2 ACME-2 pending 1 >/dev/null
  mkreview ACME-3 need-input 0

  run "$RELAY" doctor
  [ "$status" -eq 1 ]
  [[ $output == *"✖ machine.conf tiene el token de Telegram y permisos 644"* ]]
  [[ $output == *"✖ $dead (ACME-1) quedó colgado"* ]]
  [[ $output == *"⚠ 1 job(s) pendiente(s) hace más de 10 min sin slots activos"* ]]
  [[ $output == *"⚠ ACME-3 necesita una decisión"* ]]
  [[ $output == *"⚠ sin systemd"* ]]
  [[ $output == *"✔ Telegram: bot @relay_test_bot"* ]]
  [[ $output != *"abc_DEF"* ]]
  [[ $output == *"problema(s)"* ]]

  chmod 600 "$RELAY_CONFIG_DIR/machine.conf"
  "$W" recover >/dev/null 2>&1
  make_workspace
  cd "$WS"
  run "$RELAY" doctor
  [ "$status" -eq 0 ]
  [[ $output == *"Workspace acme"* ]]
  [[ $output == *"⚠ sin VALIDATE_*"* ]]
  [[ $output == *"Sin problemas"* ]]
}

# --- dispatch y sync desde el nodo remoto ---------------------------------------------------

remote_workspace() {
  make_workspace
  RWS=$RELAY_WORKSPACES_ROOT/acme
  mkdir -p "$RWS"
  for r in acme-docs acme-api acme-web; do git clone -q "$REMOTES/$r.git" "$RWS/$r" 2>/dev/null; done
}

@test "worker dispatch encuentra el workspace por la rama del ticket y encola implement" {
  remote_workspace
  ready_ticket ACME-7
  run "$W" dispatch --by @gon ACME-7
  [ "$status" -eq 0 ]
  [[ $output == "ACME-7: encolado j"*" con claude (acme, feat/ACME-7)" ]]
  f=$(ls "$S"/queue/pending/*.job)
  grep -q '^ORIGIN="bot"' "$f"
  grep -q "^DOCS_URL=\"$REMOTES/acme-docs.git\"" "$f"
  grep -q "acme-api=$REMOTES/acme-api.git" "$f"
  run "$W" dispatch ACME-7
  [ "$status" -ne 0 ]
  [[ $output == *"ya tiene un job"* ]]
  run "$W" dispatch ACME-99
  [[ $output == *"no encontré la rama de ACME-99"* ]]
  rm "$f"
  run "$W" dispatch --workspace otro ACME-7
  [[ $output == *"no encontré"* ]]
  run "$W" dispatch ACME-7 gemini
  [[ $output == *"agente desconocido"* ]]
}

@test "bot: /dispatch y /sync" {
  remote_workspace
  ready_ticket ACME-7
  export FAKE_TG_DIR=$TEST_ROOT/faketg RELAY_CURL_BIN=$RELAY_HOME/tests/fakes/curl
  mkdir -p "$FAKE_TG_DIR"
  printf 'TELEGRAM_BOT_TOKEN=123:abc_DEF\nTELEGRAM_CHAT_ID=42\n' >"$RELAY_CONFIG_DIR/machine.conf"
  chmod 600 "$RELAY_CONFIG_DIR/machine.conf"
  msg() { printf '[{"update_id":%s,"message":{"message_id":%s,"chat":{"id":42,"type":"private"},"from":{"id":42,"username":"gon"},"text":"%s"}}]\n' "$1" "$1" "$2" >"$FAKE_TG_DIR/updates.json"; }
  sent() { grep '^sendMessage ' "$FAKE_TG_DIR/calls.log" | tail -n 1 | sed 's/^sendMessage //' | jq -r .text; }
  msg 1 '/dispatch ACME-7 x;rm'
  "$B" poll
  [[ $(sent) == "Uso: /dispatch TICKET [agente]" ]]
  msg 2 '/dispatch ACME-7'
  "$B" poll
  [[ $(sent) == "ACME-7: encolado j"* ]]
  grep -q "dispatch desde el nodo remoto por @gon" "$S"/jobs/*/log
  msg 3 '/dispatch ACME-7'
  "$B" poll
  [[ $(sent) == "No se pudo: ACME-7 ya tiene un job"* ]]
  msg 4 '/sync'
  "$B" poll
  [[ $(sent) == "workspace acme"*"acme-api: fetch hecho"*"feat/ACME-7"* ]]
}

@test "sync en el nodo remoto no toca el checkout de los clones" {
  make_workspace
  push_commit_from_other acme-api main
  before=$(git -C "$WS/acme-api" rev-parse HEAD)
  cd "$WS"
  run "$RELAY" sync --no-gh
  [ "$status" -eq 0 ]
  [[ $output == *"acme-api: fetch hecho (en el nodo remoto no toco el checkout)"* ]]
  [ "$(git -C "$WS/acme-api" rev-parse HEAD)" = "$before" ]
  [ "$(git -C "$WS/acme-api" rev-parse origin/main)" != "$before" ]
}

@test "bot prune: saca del mapa preguntas y reviews que ya no existen" {
  job=$(mkjob 1 ACME-1 running 0)
  RELAY_JOB_ID=$job RELAY_TICKET=ACME-1 RELAY_WORKSPACE=acme "$RELAY_HOME/bin/relay-ask" "¿Moneda?" ARS USD >/dev/null
  mkreview ACME-5 need-input 0
  mkdir -p "$S/bot"
  cat >"$S/bot/msgmap.json" <<EOF
{"msgs":{"42:1":{"ask":"$job-1","ticket":"ACME-1"},"42:2":{"ask":"j20250101T000000Z-dead-1","ticket":"ACME-2"},
 "42:3":{"review":"ACME-5","text":"x"},"42:4":{"review":"ACME-9","text":"y"}},
 "asks":{"$job-1":{"chat":"42","msg":"1"},"j20250101T000000Z-dead-1":{"chat":"42","msg":"2"}}}
EOF
  run "$B" prune
  [ "$status" -eq 0 ]
  [ "$(jq -c '.msgs | keys' "$S/bot/msgmap.json")" = '["42:1","42:3"]' ]
  [ "$(jq -c '.asks | keys' "$S/bot/msgmap.json")" = "[\"$job-1\"]" ]
}
