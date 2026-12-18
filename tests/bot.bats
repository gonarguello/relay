#!/usr/bin/env bats
# relay-bot con la API de Telegram falsa: notificaciones salientes, respuestas por reply y
# por botón, comandos y rechazo de chats no autorizados.

load helpers

setup() {
  setup_env
  setup_fakes
  export FAKE_TG_DIR=$TEST_ROOT/faketg
  mkdir -p "$FAKE_TG_DIR" "$RELAY_CONFIG_DIR"
  export RELAY_CURL_BIN=$RELAY_HOME/tests/fakes/curl
  export RELAY_NODE=remote RELAY_NO_DRAIN=1 RELAY_REPLY_WAIT=1
  printf 'TELEGRAM_BOT_TOKEN=123:abc_DEF\nTELEGRAM_CHAT_ID=42\n' >"$RELAY_CONFIG_DIR/machine.conf"
  chmod 600 "$RELAY_CONFIG_DIR/machine.conf"
  B="$RELAY_HOME/bin/relay-bot"
  W="$RELAY_HOME/bin/relay-worker"
  JOB=j20260101T000000Z-abcd
  # un job en curso de ACME-1 con una pregunta pendiente
  mkdir -p "$RELAY_STATE_DIR/queue/running" "$RELAY_STATE_DIR/jobs/$JOB"
  printf 'JOB_ID="%s"\nTYPE="implement"\nTICKET="ACME-1"\nWORKSPACE="acme"\n' "$JOB" \
    >"$RELAY_STATE_DIR/queue/running/$JOB.job"
  RELAY_JOB_ID=$JOB RELAY_TICKET=ACME-1 "$RELAY_HOME/bin/relay-ask" "¿En qué moneda?" ARS USD >/dev/null
  ASK=$JOB-1
}

push_notification() { # <tipo> <texto> [ask]
  (
    source "$RELAY_HOME/lib/common.sh"
    source "$RELAY_HOME/lib/config.sh"
    source "$RELAY_HOME/lib/ask.sh"
    config_load_machine
    notify_push "$1" "$JOB" ACME-1 "$2" "${3:-}"
  )
}

updates() { printf '%s\n' "$1" >"$FAKE_TG_DIR/updates.json"; }
sent_texts() { grep '^sendMessage ' "$FAKE_TG_DIR/calls.log" | sed 's/^sendMessage //' | jq -r .text; }

@test "pregunta: mensaje con botones; al resolverse se edita el mensaje" {
  push_notification question "¿En qué moneda?" "$ASK"
  run "$B" flush
  [ "$status" -eq 0 ]
  [ -z "$(ls "$RELAY_STATE_DIR/notify")" ]
  body=$(grep '^sendMessage ' "$FAKE_TG_DIR/calls.log" | sed 's/^sendMessage //')
  [ "$(jq -r .chat_id <<<"$body")" = 42 ]
  [[ $(jq -r .text <<<"$body") == "❓ ACME-1 pregunta:"*"¿En qué moneda?"* ]]
  [ "$(jq -c '[.reply_markup.inline_keyboard[][0].callback_data]' <<<"$body")" = "[\"a|$ASK|0\",\"a|$ASK|1\"]" ]
  # el token nunca va en argv: lo lee del archivo de config de curl
  [ "$(cat "$FAKE_TG_DIR/token.seen")" = "123:abc_DEF" ]
  push_notification resolved "respondida en la ventana" "$ASK"
  "$B" flush
  edit=$(grep '^editMessageText ' "$FAKE_TG_DIR/calls.log" | sed 's/^editMessageText //')
  [ "$(jq -r .message_id <<<"$edit")" = 101 ]
  [[ $(jq -r .text <<<"$edit") == *"→ respondida en la ventana" ]]
}

@test "reply a la pregunta y botón llegan a relay-worker reply" {
  push_notification question "¿En qué moneda?" "$ASK"
  "$B" flush
  updates '[{"update_id":7,"message":{"message_id":500,"chat":{"id":42},"text":"USD; rm -rf ~","reply_to_message":{"message_id":101}}}]'
  run "$B" poll
  [ "$status" -eq 0 ]
  a=$RELAY_STATE_DIR/jobs/$JOB/answer.json
  [ "$(jq -r .text "$a")" = 'USD; rm -rf ~' ]
  [ "$(jq -r .via "$a")" = telegram ]
  [ "$(jq -r .ask_id "$a")" = "$ASK" ]
  [ "$(cat "$RELAY_STATE_DIR/bot/offset")" = 8 ]
  [[ $(sent_texts) == *"respuesta registrada"* ]]
  # botón: con la respuesta anterior aún en camino, avisa
  updates '[{"update_id":8,"callback_query":{"id":"cb1","data":"a|'"$ASK"'|1","message":{"message_id":101,"chat":{"id":42}}}}]'
  "$B" poll
  grep -q '^answerCallbackQuery ' "$FAKE_TG_DIR/calls.log"
  [[ $(sent_texts) == *"ya hay una respuesta en camino"* ]]
  rm "$a"
  updates '[{"update_id":9,"callback_query":{"id":"cb2","data":"a|'"$ASK"'|1","message":{"message_id":101,"chat":{"id":42}}}}]'
  "$B" poll
  [ "$(jq -r .text "$a")" = USD ]
}

@test "ignora chats no autorizados y datos de botón inválidos" {
  updates '[{"update_id":1,"message":{"message_id":5,"chat":{"id":999},"text":"/reply ACME-1 hackeado"}},
            {"update_id":2,"callback_query":{"id":"c","data":"a|$(id)|0","message":{"message_id":5,"chat":{"id":42}}}}]'
  run "$B" poll
  [ "$status" -eq 0 ]
  [ ! -f "$RELAY_STATE_DIR/jobs/$JOB/answer.json" ]
  ! grep -q '^sendMessage ' "$FAKE_TG_DIR/calls.log"
  grep -q 'chat no autorizado (999)' "$RELAY_STATE_DIR/logs/relay.log"
}

@test "comandos: /reply, /status, /help y desconocidos" {
  updates '[{"update_id":1,"message":{"message_id":5,"chat":{"id":42},"text":"/reply ACME-1 en dólares"}}]'
  "$B" poll
  [ "$(jq -r .text "$RELAY_STATE_DIR/jobs/$JOB/answer.json")" = "en dólares" ]
  updates '[{"update_id":2,"message":{"message_id":6,"chat":{"id":42},"text":"/status@relay_bot"}},
            {"update_id":3,"message":{"message_id":7,"chat":{"id":42},"text":"/reply nada"}},
            {"update_id":4,"message":{"message_id":8,"chat":{"id":42},"text":"/rm -rf"}},
            {"update_id":5,"message":{"message_id":9,"chat":{"id":42},"text":"hola"}}]'
  "$B" poll
  out=$(sent_texts)
  [[ $out == *"ACME-1: ¿En qué moneda?"* ]]
  [[ $out == *"Uso: /reply TICKET texto"* ]]
  [[ $out == *"Comando desconocido"* ]]
  [[ $out == *"contestá (reply) a su mensaje"* ]]
}

@test "sin token configurado falla claro; token con formato raro se rechaza" {
  printf 'TELEGRAM_CHAT_ID=42\n' >"$RELAY_CONFIG_DIR/machine.conf"
  run "$B" flush
  [ "$status" -ne 0 ]
  [[ $output == *"falta TELEGRAM_BOT_TOKEN"* ]]
  printf 'TELEGRAM_BOT_TOKEN="1:a/../x -o y"\nTELEGRAM_CHAT_ID=42\n' >"$RELAY_CONFIG_DIR/machine.conf"
  run "$B" flush
  [ "$status" -ne 0 ]
  [[ $output == *"formato inválido"* ]]
}
