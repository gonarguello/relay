# shellcheck shell=bash
# Preguntas de los agentes y notificaciones (docs/design.md §10.4, §14, §16).
#
# Por job, en jobs/<id>/:
#   ask.json      pregunta pendiente (una por vez)
#                 {id, job, ticket, workspace, question, options[], via: native|relay-ask,
#                  asked_at, notified, turn_at}
#   answer.json   respuesta esperando entrega {ask_id, text, via, by, at}
#   asks/<ask_id>.json  historial: la pregunta resuelta con
#                 {state, answer, answered_via, answered_by, resolved_at}
#                 state: answered (entregada en caliente) | window (la respondió el humano
#                 en la terminal) | timeout (nadie respondió: el agente se estacionó) |
#                 closed (el job terminó con la pregunta abierta)
#
# Notificaciones: notify/<epoch>-<rand>.json, solo si hay bot de Telegram configurado;
# las envía y borra relay-bot.

if [[ -n ${_RELAY_ASK_LOADED:-} ]]; then return 0; fi
_RELAY_ASK_LOADED=1

ASK_ID_RE='^j[0-9TZ]+-[0-9a-f]{4}-[0-9]+$'
# shellcheck disable=SC2034 # la usan relay-ask y relay-bot
JOB_ID_RE='^j[0-9TZ]+-[0-9a-f]{4}$'

_ask_job_dir() { printf '%s/jobs/%s' "$(relay_state_dir)" "$1"; }

ask_pending_file() { printf '%s/ask.json' "$(_ask_job_dir "$1")"; }

ask_next_id() { # <job_id>
  local d n
  d="$(_ask_job_dir "$1")/asks"
  n=0
  if [[ -d $d ]]; then n=$(find "$d" -maxdepth 1 -name '*.json' | wc -l); fi
  printf '%s-%d' "$1" $((n + 1))
}

# ask_create <job_id> <ticket> <workspace> <via> <pregunta> [opciones…] → imprime el ask_id.
ask_create() {
  local job=$1 ticket=$2 ws=$3 via=$4 question=$5 id f
  shift 5
  f=$(ask_pending_file "$job")
  [[ ! -f $f ]] || return 1
  mkdir -p "$(dirname "$f")"
  id=$(ask_next_id "$job")
  jq -n --arg id "$id" --arg job "$job" --arg t "$ticket" --arg ws "$ws" --arg q "$question" \
    --arg via "$via" --argjson at "$(date +%s)" '{id: $id, job: $job, ticket: $t, workspace: $ws,
      question: $q, via: $via,
      options: $ARGS.positional, asked_at: $at, notified: false, turn_at: null}' \
    --args "$@" | write_atomic "$f"
  printf '%s' "$id"
}

ask_get() { # <job_id> <campo jq> → valor (vacío si no hay pregunta)
  local f
  f=$(ask_pending_file "$1")
  [[ -f $f ]] || return 1
  jq -r "$2 // empty" "$f"
}

ask_update() { # <job_id> <filtro jq> [args jq…]
  local job=$1 filter=$2 f
  shift 2
  f=$(ask_pending_file "$job")
  jq "$@" "$filter" "$f" | write_atomic "$f"
}

# ask_resolve <job_id> <state> [respuesta] [vía] [quién] — mueve la pregunta al historial.
ask_resolve() {
  local job=$1 state=$2 answer=${3:-} via=${4:-} by=${5:-} f d id
  f=$(ask_pending_file "$job")
  [[ -f $f ]] || return 0
  d="$(_ask_job_dir "$job")/asks"
  mkdir -p "$d"
  id=$(jq -r .id "$f")
  jq --arg s "$state" --arg a "$answer" --arg v "$via" --arg b "$by" --argjson at "$(date +%s)" \
    '. + {state: $s, answer: $a, answered_via: $v, answered_by: $b, resolved_at: $at}' "$f" |
    write_atomic "$d/$id.json"
  rm -f "$f" "$(_ask_job_dir "$job")/answer.json"
}

# ask_find <ask_id> → JSON de la pregunta (pendiente o del historial).
ask_find() {
  local id=$1 job f
  [[ $id =~ $ASK_ID_RE ]] || return 1
  job=${id%-*}
  f=$(ask_pending_file "$job")
  if [[ -f $f && $(jq -r .id "$f") == "$id" ]]; then cat "$f"; return 0; fi
  f="$(_ask_job_dir "$job")/asks/$id.json"
  [[ -f $f ]] && cat "$f"
}

# parse_native_question <msg de hc> → JSON {question, options[]}.
# Formato observado (Claude): "answer: <pregunta> (<op1> · <op2> · …)".
parse_native_question() {
  local msg=${1#answer: } q opts=''
  q=$msg
  if [[ $msg == *")" && $msg == *" ("* ]]; then
    q=${msg% (*}
    opts=${msg##* (}
    opts=${opts%)}
  fi
  jq -n --arg q "$q" --arg o "$opts" \
    '{question: $q, options: (if $o == "" then [] else ($o | split(" · ")) end)}'
}

# --- notificaciones -----------------------------------------------------------------

notify_enabled() { [[ -n $(cfg TELEGRAM_BOT_TOKEN) && -n $(cfg TELEGRAM_CHAT_ID) ]]; }

# Clave de config de un workspace: caracteres fuera de [A-Za-z0-9_] → "_".
tg_ws_key() { printf '%s' "${1//[^A-Za-z0-9_]/_}"; }
notify_dir() { printf '%s/notify' "$(relay_state_dir)"; }

# notify_push <tipo> <job> <workspace> <ticket> <texto> [ask_id] — tipo: question|resolved|info|error
# El workspace decide a qué chat va (grupo del proyecto o el chat personal).
notify_push() {
  local type=$1 job=$2 ws=$3 ticket=$4 text=$5 ask=${6:-} d
  notify_enabled || return 0
  d=$(notify_dir)
  mkdir -p "$d"
  jq -n --arg type "$type" --arg job "$job" --arg ws "$ws" --arg t "$ticket" --arg text "$text" \
    --arg ask "$ask" '{type: $type, job: $job, workspace: $ws, ticket: $t, text: $text, ask_id: $ask}' |
    write_atomic "$d/${EPOCHREALTIME/[.,]/}-$RANDOM.json"
}

# tg_me → usuario del bot (getMe) o nada. El token va a curl en un archivo de config.
tg_me() {
  local tok
  tok=$(cfg TELEGRAM_BOT_TOKEN)
  [[ $tok =~ ^[0-9]+:[A-Za-z0-9_-]+$ ]] || return 0
  "${RELAY_CURL_BIN:-curl}" -sS --max-time 10 \
    -K <(printf 'url = "%s/bot%s/getMe"\n' "${RELAY_TELEGRAM_API:-https://api.telegram.org}" "$tok") 2>/dev/null |
    jq -r 'select(.ok == true) | .result.username // empty' 2>/dev/null || true
}

tg_pair_file() { printf '%s/bot/pair.json' "$(relay_state_dir)"; }
