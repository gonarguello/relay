#!/usr/bin/env bats
# Cambio de máquina (§10.7–§10.10, §11): checkpoint/restore del WIP, pack-context y handover,
# switch-remote, switch-local y resume. La "otra máquina" corre acá: hc falso + remote.env.

load helpers

setup() {
  setup_env
  setup_fakes
  make_workspace
  export RELAY_REMOTE_MACHINE=iris
  export RELAY_NO_DRAIN=1
  export RELAY_SWITCH_GRACE=1 RELAY_SWITCH_SETTLE=0.2 RELAY_HANDOVER_POLL=0.2 RELAY_SWITCH_POLL=0.3
  export RELAY_CLOSE_GRACE_POLLS=2 RELAY_LOCAL_TRUST_POLLS=2 RELAY_LOCAL_TRUST_SLEEP=0.1
  export RELAY_SWITCH_HANDOVER_TIMEOUT=30
  RWSR=$TEST_ROOT/remote
  RHC=$TEST_ROOT/fakehc-remote # terminales de la otra máquina
  mkdir -p "$RHC"
  printf 'RELAY_NODE=remote\nRELAY_WORKSPACES_ROOT=%s\nFAKE_HC_DIR=%s\n' "$RWSR" "$RHC" >"$FAKE_HC_DIR/remote.env"
  W="$RELAY_HOME/bin/relay-worker"
  WSP=$(cd "$WS" && pwd -P)
  cd "$WS"
}

teardown() {
  for p in "$FAKE_HC_DIR"/terms/*.pid "$RHC"/terms/*.pid; do [[ -f $p ]] && kill "$(cat "$p")" 2>/dev/null || true; done
}

wait_for() {
  local n=$(($1 * 5))
  shift
  for _ in $(seq "$n"); do "$@" && return 0; sleep 0.2; done
  return 1
}

remote() { env RELAY_NODE=remote RELAY_WORKSPACES_ROOT="$RWSR" FAKE_HC_DIR="$RHC" "$@"; }
term_idle() { grep -q idle "${2:-$FAKE_HC_DIR}/terms/$1.status" 2>/dev/null; }
libs() {
  source "$RELAY_HOME/lib/common.sh"
  source "$RELAY_HOME/lib/config.sh"
  source "$RELAY_HOME/lib/git.sh"
  config_load_machine
}
show() { git --git-dir="$REMOTES/$1.git" show "$2:$3"; }

# ticket local con trabajo: rama en docs y api, un commit y cambios sin commitear
local_work() {
  "$RELAY" init ACME-1 api 2>/dev/null
  echo hecho >"$WS/acme-api/done.txt"
  git -C "$WS/acme-api" add done.txt
  git -C "$WS/acme-api" commit -q -m "feat(ACME-1): parte hecha"
  echo "a medio hacer" >"$WS/acme-api/wip.txt"
  echo "sin commitear" >>"$WS/acme-api/README.md"
}

@test "WIP: checkpoint deja el árbol limpio y restore lo aplica sin stagear en otro clon" {
  libs
  local_work
  git -C "$WS/acme-api" rm -q --cached -r . >/dev/null
  git -C "$WS/acme-api" add -A # algo stageado, para ver que viaja igual
  echo "más" >>"$WS/acme-api/README.md"
  git_wip_check "$WS/acme-api" feat/ACME-1
  [ "$(git_wip_checkpoint "$WS/acme-api" feat/ACME-1 ACME-1)" = wip ]
  [ -z "$(git -C "$WS/acme-api" status --porcelain)" ]
  git -C "$WS/acme-api" stash list | grep -q 'relay-switch ACME-1'
  remote_has_branch acme-api feat/ACME-1
  remote_has_branch acme-api relay-wip/ACME-1
  # reintento con el árbol limpio: el WIP de origin se conserva
  [ "$(git_wip_checkpoint "$WS/acme-api" feat/ACME-1 ACME-1)" = wip ]
  remote_has_branch acme-api relay-wip/ACME-1

  d=$(other_clone acme-api)
  git -C "$d" fetch -q origin
  [ -z "$(git_restore_check "$d" feat/ACME-1)" ]
  git_checkout_remote_branch "$d" feat/ACME-1
  [ "$(git_wip_restore "$d" feat/ACME-1 ACME-1)" = restored ]
  [ "$(cat "$d/wip.txt")" = "a medio hacer" ]
  grep -q más "$d/README.md"
  git -C "$d" diff --cached --quiet
  [ "$(git -C "$d" rev-parse HEAD)" = "$(git -C "$d" rev-parse origin/feat/ACME-1)" ]
  [ -f "$d/done.txt" ]
  ! remote_has_branch acme-api relay-wip/ACME-1
}

@test "WIP: restore rechaza un WIP que no sale de origin/<rama> y checkpoint uno divergido" {
  libs
  local_work
  git_wip_checkpoint "$WS/acme-api" feat/ACME-1 ACME-1 >/dev/null
  push_commit_from_other acme-api feat/ACME-1
  d=$(other_clone acme-api)
  run git_wip_restore "$d" feat/ACME-1 ACME-1
  [ "$status" -ne 0 ]
  [[ $output == *"el WIP no sale de origin/feat/ACME-1"*"cherry-pick -n origin/relay-wip/ACME-1"* ]]
  echo local >"$WS/acme-api/l.txt"
  git -C "$WS/acme-api" add l.txt
  git -C "$WS/acme-api" commit -q -m local
  run git_wip_check "$WS/acme-api" feat/ACME-1
  [ "$status" -ne 0 ]
  [[ $output == *divergieron* ]]
}

@test "pack-context: contexto objetivo, handover.md con frontmatter y --done exige los próximos pasos" {
  local_work
  run "$RELAY" pack-context "mirá el cálculo de IVA"
  [ "$status" -eq 0 ]
  [[ $output == *"## Nota del humano"*"mirá el cálculo de IVA"* ]]
  [[ $output == *"## acme-api"*"?? wip.txt"*"parte hecha"* ]]
  [[ $output == *"relay pack-context --done"* ]]
  h=$WS/acme-docs/tickets/ACME-1/handover.md
  grep -q '^owner: local$' "$h"
  grep -q '^branch: feat/ACME-1$' "$h"
  grep -q '^heads: acme-api@' "$h"
  grep -q 'mirá el cálculo de IVA' "$h"
  run "$RELAY" pack-context --done
  [ "$status" -ne 0 ]
  [[ $output == *"Immediate Next Steps"* ]]
  # el agente reescribe el archivo sin frontmatter: relay lo repone
  printf '# ACME-1\n\n## Immediate Next Steps\n\n1. Terminar wip.txt\n' >"$h"
  run "$RELAY" pack-context --owner remote --done
  [ "$status" -eq 0 ]
  head -1 "$h" | grep -qx -- ---
  grep -q '^owner: remote$' "$h"
  grep -q 'Terminar wip.txt' "$h"
  [ -s "$RELAY_STATE_DIR/handover/ACME-1.done" ]
}

@test "switch-remote: el agente local escribe el handover, el WIP va a origin y se encola el resume" {
  "$RELAY" init ACME-1 api 2>/dev/null
  "$RELAY_HC_BIN" run --bg --name acme-1 --cwd "$WS" -- env RELAY_TICKET=ACME-1 FAKE_AGENT_MODE=work claude >/dev/null
  wait_for 10 term_idle acme-1
  run "$RELAY" switch-remote ACME-1 "seguí con el total"
  [ "$status" -eq 0 ]
  [[ $output == *"handover escrito por el agente"* ]]
  [[ $output == *"acme-api: commits pusheados y cambios sin commitear en relay-wip/ACME-1"* ]]
  grep -q '^kill acme-1$\|^kill t1$' "$FAKE_HC_DIR/calls.log"
  # docs con el handover (owner remote) y código en origin
  h=$(show acme-docs feat/ACME-1 tickets/ACME-1/handover.md)
  [[ $h == *"owner: remote"* && $h == *"Terminar wip.txt"* && $h == *"seguí con el total"* ]]
  [ "$(show acme-api feat/ACME-1 done.txt)" = hecho ]
  [ "$(show acme-api relay-wip/ACME-1 wip.txt)" = "a medio hacer" ]
  [ -z "$(git -C "$WS/acme-api" status --porcelain)" ]
  f=$(ls "$RELAY_STATE_DIR"/queue/pending/*.job)
  grep -q '^TYPE="resume"$' "$f"
  grep -q '^RESTORE="1"$' "$f"
  grep -q "^REPO_URLS=\"acme-api=$REMOTES/acme-api.git,acme-web=$REMOTES/acme-web.git\"$" "$f"

  # el remoto restaura el WIP y el agente sigue desde el handover
  remote env FAKE_AGENT_MODE=status "$W" run-job "$f"
  grep -q '?? wip.txt' "$RHC/agent.status"
  grep -q ' M README.md' "$RHC/agent.status"
  grep -q 'Terminar wip.txt' "$RHC/agent.handover"
  grep -q 'viene de otra máquina' "$RHC/runs.log"
  ! remote_has_branch acme-api relay-wip/ACME-1
}

@test "switch-remote sin agente local: handover de respaldo con la nota y lo objetivo" {
  local_work
  run "$RELAY" switch-remote --no-agent "ojo con los redondeos"
  [ "$status" -eq 0 ]
  [[ $output == *"escribo el handover con lo objetivo"* ]]
  h=$(show acme-docs feat/ACME-1 tickets/ACME-1/handover.md)
  [[ $h == *"owner: remote"* ]]
  [[ $h == *"Escrita por relay sin el agente: no había un agente local"* ]]
  [[ $h == *"ojo con los redondeos"* ]]
  [[ $h == *"- Revisar el estado de cada repo"* ]]
  [[ $h == *"?? wip.txt"* ]]
}

@test "switch-remote --self: la sesión interactiva ya escribió el handover; no busca ni cierra agentes" {
  local_work
  # un agente cualquiera en el workspace: --self no lo toca
  "$RELAY_HC_BIN" run --bg --name otro --cwd "$WS" -- env FAKE_AGENT_MODE=work claude >/dev/null
  run "$RELAY" switch-remote ACME-1 --self "seguí vos"
  [ "$status" -ne 0 ]
  [[ $output == *"primero escribí el handover"* ]]
  ! remote_has_branch acme-api relay-wip/ACME-1
  "$RELAY" pack-context --owner remote "seguí vos" >/dev/null
  h=$WS/acme-docs/tickets/ACME-1/handover.md
  printf '# ACME-1\n\n## Immediate Next Steps\n\n1. Terminar wip.txt con la sesión\n' >"$h"
  "$RELAY" pack-context --owner remote --done 2>/dev/null
  run "$RELAY" switch-remote ACME-1 --self "seguí vos"
  [ "$status" -eq 0 ]
  [[ $output == *"uso el handover que escribiste"* ]]
  [[ $output == *"cerrala"* ]]
  ! grep -q '^kill ' "$FAKE_HC_DIR/calls.log"
  h=$(show acme-docs feat/ACME-1 tickets/ACME-1/handover.md)
  [[ $h == *"owner: remote"* && $h == *"Terminar wip.txt con la sesión"* ]]
  [[ $h != *"Escrita por relay sin el agente"* ]]
  [ "$(show acme-api relay-wip/ACME-1 wip.txt)" = "a medio hacer" ]
  ls "$RELAY_STATE_DIR"/queue/pending/*.job >/dev/null
}

@test "switch-remote rechaza: job remoto en curso, rama divergida, docs fuera de la rama" {
  local_work
  remote "$W" enqueue implement TICKET=ACME-1 WORKSPACE=acme BRANCH=feat/ACME-1 >/dev/null
  run "$RELAY" switch-remote --no-agent
  [ "$status" -ne 0 ]
  [[ $output == *"ya tiene un job en iris (pending"* ]]
  rm "$RELAY_STATE_DIR"/queue/pending/*.job
  git -C "$WS/acme-api" push -q -u origin feat/ACME-1 2>/dev/null
  push_commit_from_other acme-api feat/ACME-1
  git -C "$WS/acme-api" commit -q -am "local"
  run "$RELAY" switch-remote --no-agent
  [ "$status" -ne 0 ]
  [[ $output == *divergieron* ]]
  ! remote_has_branch acme-api relay-wip/ACME-1
  git -C "$WS/acme-docs" checkout -q main
  run "$RELAY" switch-remote ACME-1 --no-agent
  [[ $output == *"no está en la rama de ACME-1"* ]]
}

@test "switch-local: el agente remoto hace el handover, el WIP viaja y se abre el agente local" {
  ready_ticket ACME-1
  id=$(remote "$W" enqueue implement TICKET=ACME-1 WORKSPACE=acme BRANCH=feat/ACME-1 AGENT=claude \
    DOCS_URL="$REMOTES/acme-docs.git" REPO_URLS="$(repo_urls)")
  remote env FAKE_AGENT_MODE=work "$W" run-slot 1 &
  slot=$!
  wait_for 20 term_idle acme-1 "$RHC"
  # el hc local también lista la terminal remota (iris/…): no es un agente local
  echo '{"address":"iris/t1","state":"live","agent":"claude-code","cwd":"/x","labels":{"relay.ticket":"ACME-1"}}' \
    >"$FAKE_HC_DIR/remote-ls.json"
  run env FAKE_AGENT_MODE=hang "$RELAY" switch-local ACME-1 "seguí en la Mac"
  [ "$status" -eq 0 ]
  [[ $output == *"iris: trabajo guardado en origin"* ]]
  [[ $output == *"acme-api: en feat/ACME-1 con el trabajo sin commitear del remoto"* ]]
  wait "$slot"
  [ "$(cat "$RELAY_STATE_DIR/jobs/$id/result")" = switched ]
  # local: ramas, WIP y handover
  [ "$(current_branch "$WS/acme-api")" = feat/ACME-1 ]
  [ "$(current_branch "$WS/acme-docs")" = feat/ACME-1 ]
  [ "$(cat "$WS/acme-api/wip.txt")" = "a medio hacer" ]
  [ -f "$WS/acme-api/done.txt" ]
  h=$WS/acme-docs/tickets/ACME-1/handover.md
  grep -q '^owner: local$' "$h"
  grep -q 'Terminar wip.txt' "$h"
  grep -q 'seguí en la Mac' "$h"
  ! remote_has_branch acme-api relay-wip/ACME-1
  # el agente local: cwd en el workspace, label del ticket, prompt de switch
  last=$(cat "$FAKE_HC_DIR/runs.log")
  [[ $last == "acme-1|$WSP|"*'"relay.ticket":"ACME-1"'*"RELAY_NODE=local"*"viene del nodo remoto"* ]]
  [[ $last == *"- Workspace: $WSP"* ]]
}

@test "switch-local sin job remoto trae lo de origin; rechaza repos locales sucios" {
  ready_ticket ACME-1
  push_commit_from_other acme-api feat/ACME-1
  echo sucio >>"$WS/acme-api/README.md"
  run "$RELAY" switch-local ACME-1 --no-agent
  [ "$status" -ne 0 ]
  [[ $output == *"acme-api tiene cambios sin commitear"* ]]
  [ "$(current_branch "$WS/acme-api")" = main ]
  git -C "$WS/acme-api" checkout -q README.md
  run "$RELAY" switch-local ACME-1 --no-agent
  [ "$status" -eq 0 ]
  [[ $output == *"no hay un agente remoto trabajando ACME-1"* ]]
  [ "$(current_branch "$WS/acme-api")" = feat/ACME-1 ]
  [ "$(current_branch "$WS/acme-docs")" = feat/ACME-1 ]
  [ "$(current_branch "$WS/acme-web")" = main ]
}

@test "resume local: respeta el owner del handover y no abre dos agentes" {
  "$RELAY" init ACME-1 api 2>/dev/null
  mkdir -p "$WS/acme-docs/tickets/ACME-1"
  printf -- '---\nowner: remote\n---\n# h\n' >"$WS/acme-docs/tickets/ACME-1/handover.md"
  run "$RELAY" resume
  [ "$status" -ne 0 ]
  [[ $output == *"owner: remote"*"relay switch-local ACME-1"* ]]
  run env FAKE_AGENT_MODE=hang "$RELAY" resume --force
  [ "$status" -eq 0 ]
  last=$(cat "$FAKE_HC_DIR/runs.log")
  [[ $last == "acme-1|$WSP|"*'"relay.role":"resume"'*"--session-id"*"relay resume: seguí desde donde quedó"* ]]
  [[ $last == *"handover.md"* ]]
  run env FAKE_AGENT_MODE=hang "$RELAY" resume --force
  [ "$status" -ne 0 ]
  [[ $output == *"ya hay un agente de ACME-1"* ]]
}

@test "worker: switch-request sin job, con job pendiente; resume-ticket reusa el último job" {
  ready_ticket ACME-1
  run remote "$W" switch-request ACME-1
  [ "$output" = none ]
  run remote "$W" switch-status ACME-1
  [ "$(jq -r .state <<<"$output")" = none ]
  id=$(remote "$W" enqueue implement TICKET=ACME-1 WORKSPACE=acme BRANCH=feat/ACME-1 AGENT=codex \
    DOCS_URL="$REMOTES/acme-docs.git" REPO_URLS="$(repo_urls)")
  run remote "$W" switch-request ACME-1
  [ "$status" -ne 0 ]
  [[ $output == *"tiene un job pendiente ($id)"* ]]
  run remote "$W" resume-ticket ACME-1
  [[ $output == *"ya tiene un job en curso o pendiente"* ]]
  remote "$W" cancel "$id" 2>/dev/null
  mkdir -p "$RELAY_STATE_DIR/jobs/$id"
  echo 11111111-2222-3333-4444-555555555555 >"$RELAY_STATE_DIR/jobs/$id/session_id"
  run remote "$W" resume-ticket ACME-1
  [ "$status" -eq 0 ]
  f=$(ls "$RELAY_STATE_DIR"/queue/pending/*.job)
  grep -q '^AGENT="codex"$' "$f"
  grep -q '^RESUME_SESSION="11111111-2222-3333-4444-555555555555"$' "$f"
  grep -q '^ORIGIN="resume"$' "$f"
}
