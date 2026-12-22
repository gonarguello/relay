# relay — Documento de diseño

> Estado: v1.1 · 2026-12-21 · F0–F7 completadas (F7: doctor, gc, recuperación de jobs colgados, /dispatch y /sync, guía de uso en `docs/usage.md`); F9 (flujo interactivo con la skill `relay`, D13) en curso; F8 (economía) propuesta — ver §7, §10.15, §19
> Alcance: spec de implementación. Lo que acá no está definido no se implementa sin actualizar este documento.

## 1. Objetivo

`relay` coordina el ciclo de vida de un ticket entre la **Mac** (trabajo interactivo), el **server Ubuntu `iris`** (ejecución delegada, cola, review loop) y los agentes **Claude Code** y **Codex CLI**. Se apoya en **herdr-app + herdr-core (`hc`)**, Bash, `flock`, Git, `git worktree`, `gh` y un bot de Telegram en el nodo remoto.

### Principios

1. **Git es el bus de datos.** Todo el contexto compartido entre máquinas y agentes vive versionado en el repo `*-docs` del workspace. El estado runtime local es descartable y reconstruible.
2. **Scripts para lo determinista, skills para el criterio.** Ningún script decide sobre código o negocio; ninguna skill hace plomería de git/locks.
3. **`hc` es la única interfaz con terminales y agentes.** Todas las llamadas pasan por `lib/hc.sh` (herdr-core es 0.1.x y su CLI cambia). `herdr-app` solo se usa para crear el *space* visible, desde la Mac.
4. **`hc` es también el transporte Mac → iris.** Se usa `hc exec --on iris`, `hc run --on iris` y direcciones `iris/tN` (conexión persistente, ~20 ms). `ssh` directo solo como fallback.
5. **Nunca adivinar.** Ante ambigüedad de negocio el agente pregunta; si nadie responde, estaciona el ticket y libera recursos.
6. **Agnóstico al agente.** El core no conoce a ningún agente por nombre: todo lo específico vive en un adaptador (`agents/<nombre>.sh`, §8.0). Cada persona elige su agente por máquina o por comando; reviewer y fixer también son configurables. v1: `claude` y `codex`.
7. **Fallar ruidoso y reversible.** Ante un estado inesperado: abortar sin tocar nada, notificar, y dejar backups antes de operaciones destructivas.

## 2. Decisiones cerradas

| # | Decisión |
|---|---|
| D1 | Agentes **interactivos** en terminales de `hc`, visibles en herdr-app (space por proyecto). |
| D2 | Canal móvil: **bot de Telegram** en iris, **solo para el nodo remoto**. Los agentes de la Mac se atienden en la ventana local (herdr-app ya avisa con sonido + toast). |
| D3 | `.env` y config de la app son **por máquina**. Relay solo invoca los scripts de arranque/parada del workspace. |
| D4 | Reviewer en dos modos: **self** (agente adversario, rondas por comentarios) y **other** (team member humano, detectado por polling). |
| D5 | **Merge automático** al aprobar. Pedir PR = conformidad funcional del humano. |
| D6 | Tras la última ronda: `[BLOCKER]` o `[MAJOR]` pendiente → **frena** (`relay:need-input`) y notifica. Solo `[MINOR]` → tickets de seguimiento + merge. |
| D7 | Modo other: **polling** con timer de systemd (5 min). |
| D8 | Repo del framework: `~/Documents/Workspace/relay`. |
| D9 | Agentes con permisos salteados **en ambos nodos** (`--dangerously-skip-permissions` / `--dangerously-bypass-approvals-and-sandbox`). Riesgo aceptado. |
| D10 | Los proyectos existentes se normalizan aparte; relay no se adapta a convenciones legacy. |
| D12 | **El ticket es del workspace, no de un repo.** `dispatch` no recibe repo: el agente trabaja en un directorio del ticket con un worktree por repo, decide cuáles toca y `relay finish` pushea solo los que tienen commits (opción A, implícita). La decisión queda en `spec.md` → "Repos afectados". |
| D11 | **Agnóstico al modelo/agente** vía adaptadores. v1 soporta Claude Code y Codex CLI; otros se agregan con un adaptador nuevo sin tocar el core. |
| D13 | **El trabajo empieza en una sesión interactiva**, no en una spec escrita a mano. El dev le cuenta al agente en qué quiere trabajar (una idea o un ticket); de la conversación salen uno o más tickets (creados o actualizados en el tracker) y sus specs. La skill `relay` conduce las transiciones (crear tickets, implementar acá o en el server, mover el trabajo, abrir el PR) usando los comandos como API. relay es un marco: no reemplaza las skills del agente para planificar, investigar, debuggear o testear, y no impone el largo de la spec (§15). |

## 3. Topología

```
┌──────────────────── Mac ────────────────────┐            ┌──────────────── iris (Ubuntu 26.04 · 15 GB · 4 cores) ─────────┐
│ herdr-app (ventana)                         │            │ herdr-core (hc) — sin ventana, linger activo                    │
│  ├─ spaces locales                          │   hc line  │  terminales de jobs, etiquetadas herdr.space=<space remoto>     │
│  └─ space "relay-<proyecto>" @iris  ◀───────┼────────────┼─▶ relay-worker (cola + flock + worktrees)                     │
│ herdr-core local (agentes de la Mac)        │ (Tailscale)│ relay-bot (Telegram ↔ hc events)  · systemd --user            │
│ relay (CLI)                                 │            │ relay-poll.timer (modo other / red de seguridad)              │
└──────────────────────┬──────────────────────┘            └──────────────────────────┬─────────────────────────────────────┘
                       └──────────────── GitHub (repos + PRs) ─────────────────────────┘
                                         Jira / Linear (MCP del DEFAULT_TRACKER_AGENT de cada nodo)
                                         Telegram ◀──▶ celular
```

- La Mac ya tiene `iris` como máquina de hc (`hc machine ls` → `connected`).
- iris **no** necesita llegar a la Mac.
- Los jobs en iris son independientes de la conexión: si la Mac o la red se caen (se observó un corte SSH de ~24 min durante F0), siguen corriendo y se ven al reconectar.

## 4. Convenciones de workspace

```
<WORKSPACES_ROOT>/<proyecto>/               ← "workspace"
├── <x>-docs/                               ← repo de docs (glob *-docs)
│   ├── .relay/project.conf                 ← marca el workspace como gestionado por relay
│   ├── .relay/team.conf
│   ├── tickets/<TICKET>/{spec.md,handover.md,question.md,answer.md}
│   └── ui-prototypes/<TICKET>/prototype.html
├── <x>-api/ , <x>-web/ , <x>-infra/ …      ← repos de código
└── .worktrees/                             ← solo en iris (§9)
```

- **Raíz del workspace**: el primer ancestro del cwd que contiene un `*-docs` con `.relay/project.conf` en el árbol de trabajo **o** en `origin/HEAD|main|master`.
- **Origen de la config**: en local manda el árbol de trabajo (salvo que el checkout esté en una rama sin config). En el nodo remoto se lee **siempre de origin** con `git show` (previo `fetch`): los clones pueden estar compartidos con otro agente en otra rama y relay nunca cambia su checkout.
- **Identidad entre máquinas**: el nombre de la carpeta (`acme`); la ruta se resuelve con `WORKSPACES_ROOT` de cada máquina.
- **Repo por alias**: `relay dispatch ACME-12 api` acepta el alias (`api` → `acme-api`) o el nombre completo.
- **Ramas**: `<tipo>/<TICKET>`, `tipo ∈ BRANCH_TYPES` (default `feat fix`). Misma rama en docs y en cada repo tocado. En el nodo remoto la rama nace local en todos los repos; solo se publica donde el agente commiteó (D12).

## 5. Estructura del repo `relay`

```
relay/
├── bin/
│   ├── relay            # CLI principal (dispatcher de subcomandos)
│   ├── relay-worker     # cola, flock, worktrees, jobs, review loop (iris)
│   ├── relay-ask        # pregunta "de texto libre" (obligatoria en Codex)
│   └── relay-bot        # bot de Telegram (iris)
├── lib/
│   ├── common.sh        # logging, errores, require_cmd, versión de bash
│   ├── config.sh        # machine/project/team conf
│   ├── workspace.sh     # descubrimiento de workspace, repos, alias
│   ├── git.sh           # ramas, WIP checkpoint/restore, worktrees
│   ├── ticket.sh        # dónde vive un ticket en este nodo; checkpoint del ticket completo
│   ├── handover.sh      # handover.md: pedido al agente, contexto, frontmatter, respaldo
│   ├── local.sh         # agente y app en la máquina local (switch-*, resume)
│   ├── hc.sh            # ÚNICO punto de contacto con hc / herdr-app
│   ├── agents.sh        # carga y valida adaptadores; API común (start/resume/session/trust/answer)
│   ├── gh.sh            # PRs, labels, comentarios, merge (siempre con -R dueño/repo)
│   ├── queue.sh         # jobs, slots, flock
│   ├── ask.sh           # preguntas y cola de notificaciones para relay-bot
│   ├── review.sh        # formato de review/fix, veredicto, estado del loop
│   └── loop.sh          # review loop en el nodo remoto: después de cada job, need-input, merge
├── agents/              # adaptadores: claude.sh, codex.sh (§8.0)
├── skills/              # relay (sesión interactiva), relay-protocol, relay-handover,
│                        # adversarial-review, pr-resolve-comments, followup-tickets
├── templates/
│   ├── spec.md · handover.md · question.md · answer.md · review-comment.md
│   ├── project.conf · team.conf · machine.conf
│   └── prompts/{implement,resume,review,fix,followup,park}.md
├── systemd/             # relay-bot.service, relay-poll.{service,timer}
├── tests/               # bats-core; hc/gh/git remoto mockeados por PATH
├── get.sh                      # instalación en una línea: clona en ~/.local/share/relay y corre install.sh
├── install.sh
└── docs/design.md
```

### Dependencias

| | Mac | iris |
|---|---|---|
| bash ≥ 5 | `brew install bash` (el sistema trae 3.2) | 5.3 ✔ |
| git, gh, jq, curl | ✔ | ✔ (`gh` logueado) |
| herdr-app | 0.1.21 ✔ | no se usa |
| herdr-core `hc` | 0.1.23 ✔ | 0.1.23 ✔ (linger ✔) |
| flock | no se usa | ✔ |
| claude / codex | ✔ | 2.1.341 / 0.174.0 ✔ |
| `timeout` (coreutils) | no hay en macOS: no usarlo; usar `--timeout` de hc | ✔ |

Scripts con `#!/usr/bin/env bash`; abortan si `BASH_VERSINFO[0] < 5`.

## 6. Configuración

Formato `KEY=VALUE`. Se **parsean** (no `source`): solo líneas `^[A-Z][A-Za-z0-9_]*=` (sufijos en minúscula permitidos, p. ej. `AGENT_EXTRA_ARGS_claude`); los valores no se evalúan (`$(…)`, `` `…` `` y `$VAR` quedan literales). Valor entre comillas dobles, simples o sin comillas; ` #comentario` final se ignora. Líneas inválidas → aviso y se ignoran.

### 6.1 Máquina — `~/.config/relay/machine.conf` (no versionado, `chmod 600`)

```bash
NODE=local                     # local | remote
WORKSPACES_ROOT=~/Documents/Workspace
REMOTE_MACHINE=iris            # nombre en `hc machine ls` (solo en local)
MAX_WORKERS=2                  # iris: 15 GB / 4 cores
VALIDATION_LEVEL=standard      # minimal | standard | full
ASK_TIMEOUT=900                # segundos esperando respuesta en caliente
AGENT_IDLE_TIMEOUT=1800        # idle sin `relay finish` → alerta
KEEP_TERMINAL_ON=failed        # resultados que dejan abierta la terminal (el resto se cierra)
DEFAULT_AGENT=claude           # cualquier adaptador instalado (claude | codex)
DEFAULT_REVIEWER_AGENT=codex
DEFAULT_FIXER_AGENT=claude
DEFAULT_TRACKER_AGENT=claude   # agente con el MCP del tracker configurado en este nodo
AGENT_EXTRA_ARGS_claude=""     # flags extra por agente (modelo, etc.); el adaptador pone los obligatorios
AGENT_EXTRA_ARGS_codex=""
TELEGRAM_BOT_TOKEN=…           # solo remoto
TELEGRAM_CHAT_ID=…             # solo remoto; único chat aceptado
POLL_INTERVAL=300
RETENTION_DAYS=30              # relay gc: jobs, reviews cerrados, handovers y notificaciones más viejos
LOG_MAX_KB=1024                # relay.log rota al pasar este tamaño…
LOG_KEEP=3                     # …y se conservan relay.log.1 … .N
```

### 6.2 Proyecto — `<x>-docs/.relay/project.conf` (versionado)

```bash
PROJECT=acme
REPOS="acme-api:api acme-web:web acme-infra:infra"   # repo:alias
BASE_BRANCH=main
BRANCH_TYPES="feat fix"
START_CMD="./start.sh"           # relativo a la raíz del workspace
START_MODE=foreground            # foreground (corre en terminal hc, se detiene con interrupt) | daemon (usa STOP_CMD)
STOP_CMD=""
TRACKER=jira                     # jira | linear | none
TRACKER_PROJECT=ACME
TRACKER_URL_TEMPLATE="https://acme.atlassian.net/browse/{TICKET}"   # link en spec.md
TRACKER_DONE_STATUS="Done"       # vacío = no transicionar
ALLOWED_AGENTS="claude codex"    # agentes admitidos en el proyecto (vacío = todos los instalados)
REVIEW_MODE=self                 # self | other
MAX_REVIEW_ROUNDS=2
MERGE_METHOD=squash              # squash | merge | rebase
VALIDATE_MINIMAL="npm run lint"                  # default para todos los repos
VALIDATE_STANDARD="npm run lint && npm test"
VALIDATE_FULL="npm run lint && npm test && npm run e2e"
VALIDATE_STANDARD_api="npm test -- --runInBand"   # por repo: VALIDATE_<NIVEL>_<alias> pisa al default
```

### 6.3 Equipo — `<x>-docs/.relay/team.conf` (versionado)

```bash
# alias=github_handle
juan=juanperez-gh
ana=ana-dev
```

### 6.4 Precedencia
flag CLI > `RELAY_*` env > project.conf > machine.conf > default.

## 7. Estado runtime (por máquina, no versionado)

```
~/.local/state/relay/
├── queue/{pending,running,done}/…job
├── locks/slot-<n>.lock
├── reviews/<T>.json                # review loop (solo remoto): PRs, ronda, máx., estado, próximo paso
├── jobs/<jobid>/{status,result,terminal,agent,session_id,summary,repos,log,runner}
│   ├── ask.json · answer.json      # pregunta pendiente / respuesta en camino
│   ├── asks/<ask_id>.json          # historial: answered | window | timeout
│   └── switch.json                 # pedido de switch-local: requested|handover|checkpoint|done|failed
├── handover/<T>.req · <T>.done     # pedido de handover en curso {owner, note} / fin (epoch)
├── notify/*.json                   # notificaciones para relay-bot (solo si hay Telegram)
├── spaces/<proyecto>            # id del space de herdr-app (solo en iris, lo escribe la Mac)
├── bot/{offset,msgmap.json}
├── gc.stamp                        # última limpieza (epoch)
└── logs/relay.log{,.1,…}
```

`runner` = `"<pid> <inicio>"` del worker que corre el job (`ps -o lstart`): si ese proceso ya no existe (reinicio del nodo, slot matado), el job está colgado y `relay-worker recover` (lo corre cada poll) lo cierra: vale el resultado de `relay finish` si el agente llegó a escribirlo; si no, falla con un resumen que dice cómo seguir (`relay resume <T>`). Sin esto, un job en `running/` sin supervisor bloqueaba al ticket para siempre (`queue_claim` saltea tickets ocupados).

**Retención (`relay gc`, F7):** rota `relay.log` al pasar `LOG_MAX_KB` y borra jobs terminados hace más de `RETENTION_DAYS` (conserva siempre el último de cada ticket, que usan `resume` y la respuesta en frío, y todos los de tickets con un job en curso o un review abierto), reviews `merged`/`manual`, `handover/*` y `notify/*` viejos. Nunca toca worktrees: eso es de `relay sync`, que mira git y los PRs. Corre sola una vez por día desde el poll (remoto) y desde `relay sync` (local), bajo `locks/gc.lock`. El bot limpia `msgmap.json` (entradas de preguntas o reviews que ya no existen) una vez por día desde su loop de salida, que es el único que lo escribe.

**`.job`** (KEY=VALUE): `JOB_ID, TYPE, WORKSPACE, TICKET, BRANCH, AGENT, DOCS_URL, REPO_URLS (repo=url,repo=url…), ROUND, PR, RESUME_SESSION, RESTORE (1 = aplicar origin/relay-wip/<T>), CREATED_AT, ORIGIN (cli|bot|poll|resume)`. Valores restringidos a `[A-Za-z0-9._:/@+=,~_-]`.

**Labels de GitHub** (los crea `relay pr` en cada repo con `--force`): `relay`, `relay:reviewing`, `relay:waiting-review`, `relay:need-input`, `relay:merging` (auto-merge esperando checks) y `relay:manual` (takeover).

**Labels hc** de toda terminal de relay: `relay=1`, `relay.ticket`, `relay.job`, `relay.role` (`implement|resume|review|fix|followup|app`), `relay.workspace`, y `herdr.space=<id>` si el space existe. Permiten `hc events --label relay=1` y `hc ls` filtrado.

**Estado del ticket** (derivado, nunca duplicado):

| Estado | Se deriva de |
|---|---|
| `draft` | existe `spec.md`, no hay rama de código |
| `ready` | rama de código existe, sin job ni PR |
| `queued` / `running` | job en `queue/pending` o `running` |
| `waiting-answer` | `jobs/<id>/ask.json` sin `answer.json`, o terminal `blocked` con `kind=question` |
| `parked` | `question.md` sin `answer.md` posterior |
| `implemented` | job `implement` cerró con `finish ok` |
| `in-review` | PR con label `relay:reviewing` o `relay:waiting-review` |
| `need-input` | PR con label `relay:need-input` |
| `merged` | PR mergeado |

## 8. Cola, slots y ejecución de jobs (iris)

### 8.0 Adaptadores de agente

El core habla con los agentes solo a través de esta interfaz. Cada adaptador es `agents/<nombre>.sh` (Bash, cargado por `lib/agents.sh`):

```bash
# --- datos ---
AGENT_NAME=claude
AGENT_BIN=claude                         # para `relay doctor`
AGENT_HC_APP=claude-code                 # valor de status.app que reporta hc
AGENT_SESSION_MODE=preassign             # preassign | discover
AGENT_QUESTION_MODE=native               # native | relay-ask
AGENT_SKILLS_DIR=~/.claude/skills
AGENT_INSTRUCTIONS_ALIAS=CLAUDE.md       # vacío si lee AGENTS.md directo

# --- comportamiento ---
agent_start_argv  <session_id> <prompt>  # imprime argv (NUL-separado) para `hc run`
agent_resume_argv <session_id> <prompt>
agent_discover_session <cwd> <since_epoch>   # solo si SESSION_MODE=discover
agent_startup_dialog <status_json> <screen>  # imprime las keys a enviar, o nada (§8.4)
agent_answer_native <t> <ask_json> <texto>   # solo si QUESTION_MODE=native
agent_preflight                              # install/doctor: pre-trust, settings
```

| | `claude` | `codex` |
|---|---|---|
| start | `claude --dangerously-skip-permissions --session-id <id> <extra> "<prompt>"` | `codex --no-daemon --dangerously-bypass-approvals-and-sandbox <extra> "<prompt>"` |
| resume | `claude … --resume <id> "<prompt>"` | `codex … resume <id> "<prompt>"` (V10) |
| sesión | preassign | discover (`~/.codex/sessions/**/rollout-*-<uuid>.jsonl` con `cwd` = worktree) |
| preguntas | native (`AskUserQuestion`) + relay-ask | relay-ask |
| diálogos | trust (hc lo detecta), bypass y promos | trust (match de pantalla) |

Reglas:
- El core **nunca** compara contra nombres de agente; solo lee los datos del adaptador.
- Agregar un agente = un archivo en `agents/` + sus tests con un `hc` mockeado. Si el agente no reporta estado a hc, el adaptador lo declara (`AGENT_HC_STATUS=none`) y la supervisión cae a `relay finish` + `relay-ask` + timeout de inactividad.
- La elección se resuelve: flag `--agent` > `DEFAULT_*_AGENT` de la máquina, y se valida contra `ALLOWED_AGENTS` del proyecto.

### 8.1 Encolar
`relay-worker enqueue <type> k=v…` escribe el `.job` (tmp + `mv` atómico) y lanza `relay-worker drain` desacoplado (`setsid`). Desde la Mac: `hc exec --on iris relay-worker enqueue …`.

### 8.2 Drain
```
for n in 1..MAX_WORKERS (si no existe la terminal relay-slot-n):
    hc run --bg --no-parent --rm --name relay-slot-n -- flock -n locks/slot-n.lock relay-worker run-slot n
```
Cada slot es una **terminal hc oculta** (sin `herdr.space`): verificado en F2 que `hc exec` mata a los procesos que deja en segundo plano (`nohup`/`setsid` no sobreviven), mientras que una terminal hc sí. El nombre único `relay-slot-n` más el `flock` impiden dos runners por slot. La toma de jobs se serializa con `locks/claim.lock`.
`run-slot` toma el job más viejo (`mv` atómico a `running/`), lo ejecuta y repite hasta vaciar `pending/`. Un ticket nunca tiene dos jobs en `running/`. Disparadores: `enqueue`, fin de job, `relay-poll.timer`.

### 8.3 Lanzamiento del agente

```
1. prepare_worktree (§9)
2. session_id = uuidgen si `AGENT_SESSION_MODE=preassign`; si es `discover`, se obtiene tras el arranque (§8.5)
3. hc run --bg --no-parent --name <nombre> --cwd <worktree>
         --label relay=1 --label relay.ticket=<T> --label relay.job=<id> --label relay.role=<type>
         [--label herdr.space=<id>]           ← si existe spaces/<proyecto>
         -- <AGENT_CMD> [--session-id <uuid> | --resume <id>] "<prompt>"
4. auto_trust (§8.4)
5. loop de supervisión (§8.6)
```

- La tarea va **en el argumento inicial** (verificado: sobrevive a los diálogos de arranque). No se usa `hc send` para el primer mensaje.
- `--no-parent`: el worker no es padre del agente; si el worker muere, el agente sigue.
- Nombre: `<ticket-lower>[-rev|-fix]` (regex hc: `[a-z0-9_-]{1,32}`).
- Variables de entorno para el agente: el prompt incluye `RELAY_TICKET`, `RELAY_JOB_ID`, `RELAY_NODE`; los scripts que el agente llama (`relay finish`, `relay-ask`) también los infieren de la rama/worktree si falta el entorno.

### 8.4 Diálogos de arranque (auto-trust)

Datos de los adaptadores v1 (`agent_startup_dialog`), observados en F0 en una carpeta nueva:

| Diálogo | Agente | Estado en hc | Frecuencia | Manejo |
|---|---|---|---|---|
| "Trust this folder" | Claude | `blocked`, `kind=permission`, `msg="trust this folder"` | por carpeta | `hc keys <t> down enter` |
| "Bypass Permissions mode" | Claude | `null` (no detectado) | una vez por máquina | se pre-acepta en `install.sh` (`skipDangerousModePermissionPrompt`) |
| Promos (p. ej. fullscreen renderer) | Claude | `blocked`, `msg="dialog open"` | una vez | se descarta con `down enter`; se registra en log |
| "Trust this folder?" | Codex | `null` (no detectado) | por carpeta | match de pantalla `Trust this folder` → `hc keys <t> enter` |

`auto_trust` corre los primeros 60 s: lee estado y pantalla cada 2 s (`hc read <t> --lines 0`) y responde **solo** a los diálogos de esta tabla. Ante cualquier otro `blocked` sin `kind=question` → notifica y no toca nada. Mitigación de fondo: `install.sh` pre-confía `<WORKSPACES_ROOT>` en la config de cada agente (V9).

### 8.5 Session IDs (implementación de los adaptadores v1)
- **Claude**: relay lo asigna con `--session-id <uuid>` (verificado). Resume: `claude --resume <uuid> "<prompt>"` (verificado: conserva el contexto).
- **Codex**: se descubre después del arranque: el `rollout-*.jsonl` más nuevo de `~/.codex/sessions/YYYY/MM/DD/` cuyo `session_meta.cwd` = worktree; el UUID es el sufijo del archivo. Resume: `codex resume <id> "<prompt>"` (V10).
- Se guarda en `jobs/<id>/session_id` y se copia a `handover.md` (frontmatter) para que el otro nodo pueda retomar si comparte el historial (no lo comparte: entre nodos se retoma por `handover.md`).

### 8.6 Supervisión

El worker hace `hc wait <t> --timeout 300` en un loop (una espera por iteración) y después evalúa:

| Condición | Acción |
|---|---|
| `jobs/<id>/status` ∈ `finished/parked/failed` (escrito por `relay finish`) | post-proceso; esperar que termine el turno (tope 60 s) y cerrar la terminal (`hc kill` + `hc rm`); la sesión queda para `--resume`. Si el resultado está en `KEEP_TERMINAL_ON` (default `failed`) queda abierta con label `relay.result` |
| estado `blocked` + `kind=question` | **pregunta** (§10.4) |
| estado `done` + `ask.json` pendiente | **pregunta** de Codex / texto libre (§10.4) |
| estado `done` sin `relay finish` ni ask, durante `AGENT_IDLE_TIMEOUT` | notificar "terminó turno sin `relay finish`"; no mata |
| estado `error` o terminal `finished` sin `relay finish` | `failed`; notificar con las últimas 30 líneas |
| otro `blocked` | notificar; no tocar |

`relay finish` lo llama **el agente**; es la única señal de "tarea terminada". El `done` de hc solo significa "terminó un turno".

### 8.7 Visibilidad en herdr-app

- El space se crea **desde la Mac** (herdr-app vive ahí): `herdr-app do space.new --machine iris --name relay-<proyecto> --folder <ws> --focus false`. El id resultante se guarda en iris (`spaces/<proyecto>`) con `hc file write --on iris`.
- Lo hacen `relay view [proyecto]` y, automáticamente, `relay dispatch` / `relay pr` si falta.
- Jobs lanzados sin space (p. ej. `/dispatch` desde Telegram con la Mac apagada) corren ocultos. `relay view` les pone el label después (`hc label iris/<t> herdr.space=<id>`, V11) y aparecen como tabs.
- Verificado (V1): terminales lanzadas desde iris o desde la Mac con `herdr.space` aparecen **en vivo** como tabs nuevas del space.

## 9. Worktrees (iris)

```
<WORKSPACES_ROOT>/<proyecto>/<repo>/                     ← clon principal (relay no cambia su checkout; puede estar compartido)
<WORKSPACES_ROOT>/<proyecto>/.worktrees/<TICKET>/        ← directorio del ticket = cwd del agente
                                         ├── <x>-docs/   ← rama del ticket (debe existir en origin)
                                         ├── <x>-api/    ← rama del ticket: la de origin si existe; si no, local desde origin/<base>
                                         └── <x>-web/
```

- `worktree_ensure`: `git fetch`; si la rama ya está en otro worktree de `.worktrees/` (p. ej. el layout anterior `.worktrees/<repo>/<T>`) y está limpio, lo **mueve** (`git worktree move`); si está en el clon principal u otro lugar, falla sin tocar nada.
- Repos de `REPOS` sin clonar en el nodo: se clonan con la URL de `REPO_URLS`; sin URL, se saltean con aviso.
- Limpieza: al mergear, y en `relay sync`: `worktree prune` y se borra un worktree de `.worktrees/` solo si **no hay un job corriendo para ese ticket**, su árbol está limpio **y** (el PR de su rama figura MERGED en gh, **o** la rama remota fue borrada y su punta está contenida en `origin/<base>`). Con squash-merge sin gh no hay forma segura de saberlo: se conserva.
- En la Mac no hay worktrees (fuera de alcance v1).

## 10. Comandos

Todos aceptan `-h`. Salida humana a stderr (`✔ ✖ ⚠ →`), datos a stdout. Código ≠ 0 ante cualquier fallo.

### 10.0 `relay setup [--docs <dir>] [--yes] [--force] [--telegram]` — Local
En la raíz de un workspace, con una terminal, es un asistente: repos del proyecto (los git hermanos del único `*-docs`; el alias `[a-z0-9_]` no se pregunta: se conserva el configurado o es el nombre sin `<x>-`, y solo nombra claves como `VALIDATE_STANDARD_<alias>`, porque el agente decide qué repos toca), rama base (default `origin/HEAD`), `VALIDATE_STANDARD_<alias>` sugerido por repo (`package.json` lint/typecheck/test con su gestor según el lockfile, `Makefile` check/test, `go.mod`, `Cargo.toml`, `pyproject.toml`, `Gemfile`+`spec/`, `composer.json`), `START_CMD`, `REVIEW_MODE` y revisores (`team.conf`, validados con `gh api users/<u>`), tracker (Jira/Linear: `TRACKER_PROJECT`, `TRACKER_URL_TEMPLATE`, `TRACKER_DONE_STATUS`), grupo de Telegram y commit+push de `.relay/` en la rama base de docs (si el checkout está en otra rama, vía un worktree temporal de `origin/<base>`, sin tocarlo). La config existente (árbol u origin) da los defaults; las claves se escriben con `config_file_set` (reemplaza en el lugar, conserva el resto y los comentarios). Sin terminal o con `--yes`: genera con lo detectado, no commitea y no pisa sin `--force`. `--telegram`: solo el paso del grupo.

**Nota para los agentes (F9):** al final del asistente, si la raíz del workspace no está dentro de un repo git, ofrece escribir en `<ws>/AGENTS.md` y `<ws>/CLAUDE.md` (por máquina) un bloque entre `<!-- relay:begin … -->` y `<!-- relay:end -->` que dice que el workspace usa relay y que usen la skill `relay`. Si el bloque ya está, lo actualiza sin preguntar y conserva el resto del archivo.

**Grupo de Telegram:** `relay-worker tg-pair <ws>` (en el nodo del bot, vía `hc exec` desde local) escribe `bot/pair.json` con un código de 4 dígitos que vence en 10 min; el humano agrega el bot al grupo y manda `/vincular@<bot> <código>` (con privacy mode el bot recibe comandos dirigidos a él). El bot, antes de descartar chats desconocidos, acepta ese comando solo del dueño (`TELEGRAM_CHAT_ID`) y con el código vigente: escribe `TELEGRAM_CHAT_<ws>` en `machine.conf` y marca el vínculo `done`; `relay setup` lo ve con `tg-pair-status`. Los dos loops del bot recargan `machine.conf` cuando cambia su mtime.

### 10.1 `relay init <TICKET> [repo…] [--type feat|fix] [--spec <archivo|->] [--no-checkout|--adopt] [--push]` — Local
Valida todo antes de modificar nada (repos limpios, fetch, el ticket no tiene rama en ningún repo, `tickets/<T>` no existe en la base) → base actualizada por ff → rama `<tipo>/<T>` en docs → `tickets/<T>/spec.md` desde plantilla (override por proyecto en `<x>-docs/.relay/templates/`) y commit `docs(<T>): spec inicial` → misma rama en los repos indicados. No pushea salvo `--push`.

- `--spec`: la spec que escribió el agente con el humano (archivo o stdin). Se descarta su frontmatter y se usa el de la plantilla; commit `docs(<T>): spec`. Avisa si falta el H1 (título del PR). También reemplaza la spec de un ticket de seguimiento que ya estaba en la base.
- `--no-checkout`: no toca ningún checkout ni exige docs limpio: la rama nace de `origin/<base>` (sin upstream) y la spec se commitea en un worktree temporal de docs que se borra al terminar. No admite repos ni `--adopt` (el agente decide los repos cuando lo implementa). Para tickets que se despachan o quedan para después, y para crear varios tickets seguidos.
- `--adopt`: el trabajo en curso es del ticket. Repos de código con cambios sin commitear, o en la base con commits que no están en `origin/<base>`, pasan a la rama del ticket con `checkout -b` (los cambios viajan sin commitear); si tenían commits locales en la base, la base vuelve a `origin/<base>` (esos commits quedan en la rama del ticket). Desde otra rama que no es de ticket también se adopta (la rama parte de ahí, con aviso); con trabajo en la rama de otro ticket, falla sin tocar nada. Docs tiene que estar limpio (queda en la rama del ticket).
- `--push`: pushea la rama de docs (habilita `/dispatch` desde Telegram, que busca la rama en origin).

`relay branch <T> [repo…]` pone docs en la rama del ticket si no está (exige docs limpio; trae la rama de origin si hace falta) y crea o trae la rama en los repos indicados. Sin repos sirve para retomar acá un ticket creado con `--no-checkout` o en otra máquina.

`relay spec <T> [<archivo>|-]`: sin archivo imprime la spec (rama local u origin). Con archivo reemplaza el cuerpo y conserva el frontmatter: si docs está en la rama del ticket commitea ahí (solo ese archivo); si no, en un worktree temporal. Antes trae la rama de origin por fast-forward (diverged → error). Si la rama ya estaba en origin, pushea. Commit `docs(<T>): actualiza la spec`; sin cambios no commitea.

### 10.2 `relay sync` — Local y remoto
Por repo: `fetch --all --prune`; si está en `BASE_BRANCH` y limpio → `merge --ff-only`; `worktree prune` + limpieza de worktrees mergeados; listado de ramas `feat/*|fix/*` con ahead/behind, PR y labels.

### 10.3 `relay dispatch <TICKET> [agente]` — Mac → iris
1. La rama del ticket existe en docs con `tickets/<T>/spec.md`; sin cambios sin commitear en docs ni en los repos que ya tengan la rama (si hay → sugerir `switch-remote`).
2. `git push` de docs y de las ramas de código que ya existan localmente (las demás las crea el nodo remoto si el agente las necesita).
3. Asegura el space (§8.7).
4. `hc exec --on iris relay-worker enqueue implement TICKET BRANCH AGENT DOCS_URL REPO_URLS …`.
5. Muestra job id y la tab donde verlo.

### 10.4 Preguntas del agente

Dos canales, misma resolución:

| Canal | Quién lo usa | Cómo se detecta |
|---|---|---|
| Pregunta nativa del agente | adaptadores con `AGENT_QUESTION_MODE=native` (v1: Claude, `AskUserQuestion`) | hc: `blocked`, `kind=question`, `msg="answer: <pregunta> (<op1> · <op2>)"` |
| `relay-ask "<pregunta>"` | todos los agentes; obligatorio si `AGENT_QUESTION_MODE=relay-ask` (v1: Codex) | escribe `jobs/<id>/ask.json` y **retorna en el acto** con: "Pregunta registrada. Terminá tu turno sin hacer nada más y esperá la respuesta." → el turno termina en `done` |

`relay-ask` **no bloquea**: así se evitan los timeouts de las tools de shell de los agentes (V5 resuelto por diseño).

Al detectar una pregunta, el worker:
1. Registra la pregunta (texto + opciones si las hay) en `ask.json`.
2. Notifica: Telegram (si remoto) con las opciones como botones y `force_reply` para texto libre. En la Mac, herdr-app ya hace sonido + toast.
3. Espera `answer.json` hasta `ASK_TIMEOUT`.
4. **Respuesta** → entrega en caliente (§10.5).
   **Respuesta directa en la ventana**: el humano puede escribir en la tab del agente (es la terminal real). El worker lo detecta cuando el estado pasa a `working` (o `turn` avanza) sin `answer.json`: marca la pregunta como resuelta (`answered_via=window`), cancela el timeout y edita el mensaje de Telegram ("respondida desde la ventana"). Un reply de Telegram que llegue después se rechaza con aviso, nunca se inyecta a un agente que ya siguió.
5. **Timeout** → si está en el diálogo de `AskUserQuestion`: `hc keys <t> esc`. Luego `hc send <t> "<prompt park>"`: el agente escribe `tickets/<T>/question.md`, commitea el WIP y llama `relay finish parked`. El worker pushea docs y código, cierra el agente, guarda `session_id` y libera el slot.

**Implementación (F3):** un solo escritor por terminal: el supervisor del job es el único que entrega respuestas. `relay reply`/Telegram solo escriben `answer.json`; el supervisor la entrega en su próxima vuelta (≤ 3 s) y mueve la pregunta a `asks/`. Detección de respuesta en la ventana: nativa → el diálogo dejó de estar `blocked/question`; `relay-ask` → el `turn` de hc avanzó respecto del que tenía al terminar el turno de la pregunta. Una respuesta posterior con `--ask <id>` de una pregunta ya resuelta se rechaza; si la pregunta venció (`timeout`) y el ticket quedó estacionado, esa misma respuesta se usa en frío.

### 10.5 `relay reply <TICKET> "<respuesta>"` — Local, remoto o Telegram
- **En caliente** (hay `ask.json` sin `answer.json`):
  - Pregunta nativa: el adaptador implementa `agent_answer_native` (Claude: si la respuesta coincide con una opción → `hc keys <t>` hasta esa opción + `enter`. Si no → navegar a "Type something else" (última opción) y `hc send --force <t> "<texto>"`, verificado).
  - `relay-ask`: `hc send <t> "Respuesta del humano: <texto>"` (común a todos).
  - Desde la Mac apunta a `iris/<t>` directamente.
- **En frío** (`parked`): escribe `tickets/<T>/answer.md`, commit + push de docs y encola `resume` con `RESUME_SESSION=<session_id>`: `--resume` retoma con todo el contexto original (verificado en Claude). Si la sesión no existe → sesión nueva con spec + handover + question + answer (el adaptador lo decide con `agent_session_exists`).
- Lo resuelve `relay-worker reply` en el nodo remoto; `relay reply` en la Mac lo llama vía `hc exec` y el bot directo. El texto viaja siempre como argumento (nunca por un shell).

### 10.6 `relay finish ok|parked|failed ["resumen"]` — lo llama el agente
Desde el directorio del ticket o cualquiera de sus repos (en local: repos del workspace parados en la rama del ticket).
1. **Repos tocados** = repos de código con cambios sin commitear o commits sobre `origin/<base>`. Los demás se ignoran (su rama local no se publica).
2. `ok`: valida **todos** los tocados antes de modificar nada (`VALIDATE_<NIVEL>_<alias>`, si no `VALIDATE_<NIVEL>`); si alguno falla → error al agente (sale ≠ 0) y no commitea ni pushea nada.
3. Por repo tocado: commit de restos (`chore(<T>): cambios pendientes…`) y push (código de salida real; el ruido `remote:` de GitHub se filtra).
4. Docs: commit de `tickets/<T>` (y `ui-prototypes/<T>`) y push.
5. Escribe `jobs/<id>/{status,summary,repos}`.
Tras `implement ok`: notificación "listo para probar". **No** abre PR.

### 10.7 `relay switch-remote ["nota"]` — Mac
1. Ubica el agente local del ticket (`hc ls` local, label `relay.ticket` o rama actual).
2. `hc send --wait <t> "Usá la skill relay-handover. Nota: <nota>"` → escribe `handover.md` con `owner: remote`.
3. Detiene la app local (`START_MODE=foreground` → `hc interrupt app-<proyecto>`; `daemon` → `STOP_CMD`).
4. Checkpoint WIP (§11) + push de docs.
5. `hc exec --on iris relay-worker enqueue resume ticket=… restore=1` → restaura el WIP y abre el agente con el prompt `resume`.
6. Cierra el agente local.

`--self` (F9): lo corre el agente de la sesión interactiva (skill `relay`) fuera de herdr, o donde relay no lo identifique por `HC_TERMINAL_ID`. Exige un handover marcado en la última hora (`relay pack-context --owner remote … --done`), no busca ni cierra agentes y sigue igual (app, checkpoint, `resume` remoto). La sesión no debe seguir con el ticket.

### 10.8 `relay switch-local ["nota"]` — Mac
1. `hc send --wait iris/<t> "Usá la skill relay-handover. Nota: <nota>"` (`owner: local`).
2. `hc exec --on iris relay-worker checkpoint <T>` → detiene la app remota, checkpoint WIP + push, cierra el agente, libera el slot.
3. Local: restore WIP (§11), levanta la app (`hc run --bg --name app-<proyecto> -- <START_CMD>`) y abre `relay resume` en una tab nueva del space local.

**Implementación (F4) de switch-remote:** valida todo antes de tocar nada (job remoto del ticket, ramas no divergidas vía `git_wip_check`). El agente local se ubica por label `relay.ticket` o, si no, por ser el único agente (`hc ls` → `agent`) cuyo `foreground.cwd` está dentro del workspace; `--terminal` / `--no-agent` lo resuelven a mano. El pedido de handover espera la marca de `relay pack-context --done` (tope `SWITCH_HANDOVER_TIMEOUT`, 600 s); si el agente está trabajando se espera `RELAY_SWITCH_GRACE` y se interrumpe (`hc interrupt`), si está en un diálogo se cierra con `esc`. Sin agente, o si no termina a tiempo, relay escribe un **handover de respaldo** (nota + estado objetivo de cada repo). Si quien corre el comando es el propio agente (`HC_TERMINAL_ID`), exige que ya haya hecho el handover y no se cierra a sí mismo. Después: cierra el agente, baja la app, `ticket_checkpoint` y encola `resume` con `RESTORE=1`.

**Implementación (F4) de switch-local:** todo lo que toca la terminal remota lo hace su supervisor (un solo escritor, como en §10.4). La Mac valida sus repos (limpios, rama local no adelantada), escribe el pedido con `relay-worker switch-request` y consulta `switch-status` cada 3 s hasta `done` (tolera cortes; tope `SWITCH_TIMEOUT`, 900 s). El supervisor: cierra la pregunta pendiente si había, pide el handover (`owner: local`), cierra la terminal, `ticket_checkpoint`, baja `app-<ws>` y termina el job con resultado `switched`. Si no hay job remoto vivo, la Mac trae lo que esté en origin: re-ejecutar `switch-local` completa un cambio cortado.

### 10.9 `relay pack-context ["nota"]` — interno
Junta insumos objetivos para la skill `relay-handover`: `git status`, `diff --stat` contra la base, últimos commits, preguntas abiertas, nota del humano. Escribe solo el frontmatter (`ticket`, `owner`, `updated_at`, `node`, `branch`, `session_id`, `heads` = `repo@sha` de los repos con trabajo). La redacción la hace el agente. Owner y nota salen del pedido de relay en curso (`handover/<T>.req`): no viajan por la línea de comandos del agente.

`relay pack-context --done` verifica que "Immediate Next Steps" tenga contenido, **repone el frontmatter** (aunque el agente haya reescrito el archivo) y deja la marca `handover/<T>.done` que espera quien pidió el handover.

### 10.10 `relay resume [--agent <nombre>] [TICKET]` — Local o remoto
Ticket inferido por la rama si no se pasa. Abre el agente con el prompt `resume` (spec, handover, answer; seguir desde *Immediate Next Steps*). Si `handover.owner` ≠ este nodo → advierte y pide `--force`.
Local: tab nueva del space local de herdr-app (el de `folder` = raíz del workspace; se crea si falta), cwd = raíz del workspace, labels `relay.ticket` / `relay.role=resume`, sesión preasignada en `RELAY_SESSION_ID` y auto-trust breve. Remoto: `relay-worker resume-ticket` encola un `resume` con los datos del último job y retoma su sesión si el agente es el mismo.

### 10.11 `relay pr <TICKET> [--reviewer <alias>|--self]` — Local
Un PR por cada repo con la rama del ticket en origin, con links cruzados entre ellos y a la spec. El review loop evalúa el ticket completo (todos sus PRs) contra la spec.

Sin cambios sin commitear ni `relay-wip/<T>` en origin → push → `gh pr create` (título `<T>: <título de spec>`, body = spec + links; labels `relay`, `relay:reviewing`) → self: `enqueue review round=1`; other: pide review a `<handle>` (API REST), label `relay:waiting-review`.

**Implementación (F5):** corre en la Mac y valida todo antes de tocar nada: sin cambios sin commitear en los repos que están en la rama, sin ramas divergidas, sin `relay-wip/<T>` en ningún origin y sin job del ticket en el remoto. Pushea lo adelantado y abre (o reutiliza, si ya hay uno abierto de esa rama) un PR por cada repo cuya rama en origin tenga commits sobre la base. El docs **no** lleva PR: se mergea al final (§13.5). Título `<T>: <título del H1 de la spec>`; body con marcador `<!-- relay ticket=T -->`, link al tracker y a la spec, la lista de todos los PRs del ticket (se reescribe en cada PR después de crearlos) y la spec sin frontmatter. Después `relay-worker review-start` registra el estado en `reviews/<T>.json` y, en modo self, encola `review ROUND=1 PR=repo:n,…`. `gh` siempre con `-R dueño/repo` sacado del origin.

### 10.12 `relay review <TICKET> continue|merge|takeover`
Resuelve un PR en `relay:need-input` (§13.4). También desde botones de Telegram (`r|<T>|<acción>`, solo sobre el aviso que mandó el bot a ese chat) y con `/review <T> <acción>`. `relay review <T> status` muestra el estado.

### 10.13 `relay view [proyecto]` — Mac
Crea o recupera el space `relay-<proyecto>` @iris y etiqueta los jobs vivos que estén ocultos.

### 10.14 `relay status [--remote|--all]`
F1 (hecho): repos (rama, árbol, distancia a la base) y tickets derivados de ramas locales/origin + archivos de docs + PRs de gh (`--fetch`, `--no-gh`). F2+ suma cola remota y terminales. Tabla final: ticket · repo · estado (§7) · nodo · terminal · PR · antigüedad. Fuente: `hc ls` (local + `iris/`), cola remota y `gh pr list --label relay`. Más las últimas 20 líneas de `relay.log` de iris.

### 10.15 `relay doctor [--remote]` — Local y remoto (F7)
Diagnóstico de la máquina: dependencias (versiones, `gh auth`, `hc` responde), instalación (relay del PATH, `machine.conf` y sus permisos, enteros válidos, `WORKSPACES_ROOT`, estado escribible), agentes (instalados, skills enlazadas; en remoto, los agentes de cada rol instalados), nodo remoto desde local (responde, `NODE=remote`, mismo commit de relay), servicios en remoto (`relay-poll.timer`, `relay-bot` si hay Telegram, linger, `getMe` sin mostrar el token), cola (jobs colgados, pendientes sin slots, preguntas, reviews en need-input) y mantenimiento (tamaño del log y del estado, última limpieza, lo que borraría gc, directorios de ticket sin actividad hace 7+ días). Dentro de un workspace, además: repos clonados con origin y `origin/<base>`, permiso en GitHub (`viewerPermission` ≥ WRITE), `VALIDATE_*`, revisores si `REVIEW_MODE=other`, `ALLOWED_AGENTS`, tracker. Imprime en stdout (así vuelve por `hc exec`); sale con 1 si hay algún ✖. `--remote` lo corre también en `REMOTE_MACHINE`.

### 10.16 `relay gc [--dry-run]` — Local y remoto (F7)
Ver retención en §7.

### 10.17 Instalación y `relay update [--ref <ref>] [--remote]` (F7)
**Asistente** (`lib/install-wizard.sh`, preguntas en `lib/ui.sh`): sin opciones de modo y con una terminal (`get.sh` le pasa `/dev/tty` porque stdin es el pipe de curl), o con `--yes` (acepta lo detectado). Pregunta rol (detecta macOS → local; Linux sin `DISPLAY` y con systemd → remoto), `WORKSPACES_ROOT`, server (`hc machine ls --json`; avisa si no tiene relay), agentes (los instalados; en remoto implementador, revisor —default otro— y `MAX_WORKERS` con núcleos y RAM a la vista), timer, Telegram (token sin eco validado con `getMe`; el chat sale del último mensaje privado al bot vía `getUpdates`, que se confirma con `offset` para que el bot no lo procese; si el bot corría se detiene mientras tanto) y linger (corre `sudo loginctl enable-linger`). Lo respondido se escribe en `machine.conf` con `config_file_set` y se guarda como flags en `install-args`. Con opciones de modo no pregunta nada.

`curl -fsSL https://raw.githubusercontent.com/gonarguello/relay/main/get.sh | bash -s -- <opciones de install.sh>`: `get.sh` es sh portable; busca un bash ≥ 5 (PATH o Homebrew), clona o actualiza (solo fast-forward, nunca con cambios locales) `RELAY_REPO` en `RELAY_DIR` (default `~/.local/share/relay`) en `RELAY_REF` (default `main`) y ejecuta su `install.sh`. `install.sh` guarda sus argumentos en `<estado>/install-args`; `relay update` hace fetch, avanza la rama (o cambia a `--ref`), y si hubo cambios ejecuta el `install.sh` nuevo con esos argumentos (que reinicia bot y timer si estaban). `--remote` lo corre en el nodo remoto vía `hc exec`. El repo es público desde 2026-12-21 (historial anonimizado: autor noreply, sin nombres de proyectos ni personas).

## 11. Checkpoint WIP y restore

**Checkpoint** (origen):
```
git push origin <tipo>/<T>
git add -A && git commit -m "relay-wip(<T>): <ts>" --no-verify
git push -f origin HEAD:refs/heads/relay-wip/<T>
git reset --soft HEAD~1 && git reset
git stash push -u -m "relay-switch <T> <ts>"      # backup; deja el árbol limpio
```

**Restore** (destino):
```
git fetch origin
git checkout -B <tipo>/<T> origin/relay-wip/<T>
git reset origin/<tipo>/<T>                       # rama = commits reales; WIP sin stagear
git push origin --delete relay-wip/<T>
```

No se preserva staged vs unstaged; los ignorados no viajan (D3). Si el destino tiene cambios sin commitear en esa rama → abortar. `handover.md` lleva `owner: local|remote` para evitar trabajo divergente.

**Implementación (F4):**
- Se aplica a docs y a cada repo del ticket. En docs, `tickets/<T>` (con el handover) va como commit real `docs(<T>): handover → <destino>`; lo demás, como WIP.
- La rama se publica si tiene commits sobre la base o si hay WIP (el WIP siempre se apoya en `origin/<rama>`). Un repo intacto no se publica.
- Antes de modificar nada se validan todos los repos: rama correcta, sin divergencia con origin, y no "atrasada con cambios" (habría que integrar primero).
- El commit WIP va con `--no-verify` y sin firma. Si su push falla se deshace y los cambios quedan como estaban.
- Restore: exige que el WIP salga exactamente de `origin/<rama>` y que el destino esté ahí y limpio; si no, aborta y sugiere `git cherry-pick -n origin/relay-wip/<T>`.
- Un checkpoint con el árbol limpio borra un `relay-wip/<T>` viejo de origin, salvo que salga de la `origin/<rama>` actual (un reintento: se conserva).

## 12. Prompts (`templates/prompts/`)

Todos empiezan con "Usá la skill `relay-protocol`" e incluyen `RELAY_TICKET`, `RELAY_JOB_ID`, `RELAY_NODE` y rutas absolutas a docs.

| Prompt | Instrucción principal |
|---|---|
| `implement` | Leer spec (+ handover/answer), implementar, commits atómicos, `relay finish ok`. |
| `resume` | Leer spec, handover, question/answer; seguir desde *Immediate Next Steps*. |
| `review` | Skill `adversarial-review` sobre PR #N, ronda R de MAX. |
| `fix` | Skill `pr-resolve-comments` sobre el último review del PR #N. |
| `followup` | Skill `followup-tickets` con los pendientes del PR #N. |
| `park` | Nadie respondió: escribir `question.md`, commit WIP, `relay finish parked`. |
| `handover` | Pausar, skill `relay-handover` (`pack-context` → handover.md → `pack-context --done`), no commitear ni seguir. |

`resume` es uno solo para los dos nodos: `{{LAYOUT}}` describe el directorio del ticket (remoto) o el workspace (local) y `{{REASON}}` dice por qué se retoma (respuesta en answer.md, cambio de máquina con WIP aplicado, o `relay resume`).

## 13. Review loop post-PR

### 13.1 Formato de hallazgos (modo self)
Un comentario por ronda:
```markdown
<!-- relay-review round=1 verdict=CHANGES -->
## relay review · ronda 1/2
- [MAJOR] R1-1 `src/orders/service.ts:88` — no valida stock negativo (spec §3.2). **Fix sugerido:** …
- [MINOR] R1-2 `src/orders/dto.ts:12` — nombre inconsistente con la spec.
```
Veredicto: `LGTM` · `CHANGES` · `BLOCKER`. `lib/review.sh` parsea el marcador y los tags: **el script decide el flujo, el agente solo emite hallazgos.** El fixer responde con `<!-- relay-fix round=N -->`: por ID, `Fixed (sha)` o `Won't fix: <razón>`.

### 13.2 Algoritmo (modo self)
`MAX_REVIEW_ROUNDS` = cantidad de reviews; fixes = `MAX-1`.
```
for R in 1..MAX:
    review(R); v = veredicto(R)
    if v == LGTM:    merge(); exit
    if v == BLOCKER: need_input("blocker"); exit
    if R == MAX:
        if pendientes ∋ MAJOR: need_input("major pendiente"); exit
        else:                  followup(pendientes); merge(); exit
    fix(R)
```
Cada `review`/`fix` es un job de la cola. El reviewer valida con `VALIDATION_LEVEL` y puede levantar la app.

### 13.3 Modo other (`relay-poll.timer`)
Cada `POLL_INTERVAL`, PRs con `relay:waiting-review`: `CHANGES_REQUESTED` más nuevo que el último fix → `fix` + re-pedir review; `APPROVED` → `merge()`; más de `MAX_REVIEW_ROUNDS` ciclos → `need_input("rondas agotadas")`.

**Implementación (F6):**
- **Timer**: `install.sh --node remote --poll` instala `relay-poll.{service,timer}` (systemd `--user`, `OnUnitActiveSec=POLL_INTERVAL`). `relay-worker poll` recorre `reviews/*.json` en `waiting-review` (modo other) o `merging` (auto-merge esperando checks, también en modo self), saltea los tickets con un job activo y al final despierta la cola (red de seguridad).
- **Quién cuenta**: solo los reviews del `<handle>` asignado (`relay pr --reviewer <alias>` → team.conf), sin distinguir mayúsculas. Los de otras personas no mueven el loop. `seen_at` (inicio del pedido o último ciclo procesado) evita reprocesar un pedido de cambios viejo.
- **Pedido de cambios** (el último review decisivo de la persona en algún PR es `CHANGES_REQUESTED` posterior a `seen_at`): relay convierte cada comentario suyo desde el último ciclo (cuerpo del review y comentarios en el código, de reviews `CHANGES_REQUESTED` y `COMMENTED`) en un hallazgo `[MAJOR] R<R>-<n>` con el repo, `archivo:línea`, el texto en una línea y el link. Lo escribe en `state/reviews/<T>/review-<R>.md`; el job `fix` lo copia al docs del ticket antes de lanzar al fixer y queda versionado con `fix-<R>.md`. Al terminar el fix, relay publica la respuesta en los PRs, vuelve a pedir review a la persona y pasa a `waiting-review`.
- **Aprobación**: todos los PRs abiertos tienen como último review decisivo de la persona un `APPROVED` **sobre la punta actual** (`commit_id == headRefOid`); una aprobación anterior al último fix no alcanza. Lo que la persona escribió al aprobar (y en reviews `COMMENTED` desde el último ciclo) pasa a hallazgos `[MINOR]` en `review-<R+1>.md` y queda pendiente: `merge()` y después followup, como un LGTM con MINORs en modo self. Aprobar sin texto → merge sin followup.
- **Rondas**: en modo other `MAX_REVIEW_ROUNDS` cuenta ciclos de corrección: el pedido de cambios número `max+1` → need-input (`continue` sube `max` y corre ese fix; `merge` manda los comentarios a followup).
- PR mergeado a mano → se cierra docs como siempre; PR cerrado sin mergear → need-input.
- **Concurrencia**: `poll`, `relay review` y el cierre de cada job del loop toman un lock por ticket (`locks/review-<T>.lock`; `poll` no espera, saltea).

### 13.4 `need_input(motivo)`
Label `relay:need-input`, comentario con el motivo, Telegram con botones:

| Botón | Acción |
|---|---|
| **Otra ronda** | `relay review <T> continue` → un fix + un review extra |
| **Mergear + tickets** | `relay review <T> merge` → `followup` + `merge()` |
| **Lo tomo yo** | `relay review <T> takeover` → libera slot, label `relay:manual` |

### 13.5 `merge()`
1. Con checks requeridos → `gh pr merge --auto --<MERGE_METHOD> --delete-branch`; sin ellos → merge directo.
2. Cuando todos los PRs de código del ticket están mergeados → merge de la rama de docs a `main`.
3. `TRACKER_DONE_STATUS` → transición del ticket (job corto de `DEFAULT_TRACKER_AGENT`).
4. Limpieza de worktrees y terminales; notificación.

### 13.6 `followup(pendientes)`
Skill `followup-tickets`, ejecutada por `DEFAULT_TRACKER_AGENT` (el que tenga el MCP del tracker; `relay doctor` lo verifica; en iris hoy: Claude con Atlassian): agrupa por tema → crea tickets en `TRACKER` → `docs/tickets/<NUEVO>/spec.md` (hallazgo, link al PR, ticket padre) → comenta links en el PR → push de docs a `main`.

### 13.7 Identidad
Los agentes usan la cuenta `gh` de iris (la misma del dueño). Sin approve/request-changes en modo self; el veredicto vive en el marcador HTML.

### 13.8 Implementación (F5)

- **Los agentes escriben archivos, relay publica y decide.** El reviewer escribe `tickets/<T>/review/review-<R>.md` y el fixer `fix-<R>.md` en el docs del ticket (versionados). `relay finish` sabe en qué job está (`RELAY_ROLE`, `RELAY_ROUND`, los pone el worker): en `review` exige el formato (§13.1: marcador, IDs `R<R>-<n>`, un BLOCKER exige veredicto BLOCKER, un MAJOR prohíbe LGTM), no valida ni publica código y rechaza cambios en los repos; en `fix` exige una respuesta por cada MAJOR/MINOR además de validar y pushear como siempre; en `followup` no toca código. Los errores de formato le llegan al agente, que corrige y reintenta. Al cerrar el job, el worker publica el archivo como comentario en todos los PRs del ticket y sigue el algoritmo de §13.2. El veredicto lo calcula relay con los tags (manda sobre el marcador).
- **Agentes por rol**: `review` → `DEFAULT_REVIEWER_AGENT`, `fix` → `DEFAULT_FIXER_AGENT`, `followup` → `DEFAULT_TRACKER_AGENT`. Sesión nueva en cada job; el prompt apunta a los reviews y fixes anteriores.
- **Orden del cierre**: merge de los PRs de código → (si hay pendientes o `TRACKER_DONE_STATUS`) job `followup` → merge de la rama de docs a la base → limpieza. El followup va **después** del merge de código (la transición del tracker ocurre con el código ya mergeado) y antes del de docs, así las specs de los tickets nuevos viajan en el mismo merge. Con `TRACKER=none` los tickets de seguimiento usan IDs locales (`<PREFIJO>-<n>`, el siguiente libre en `tickets/`).
- **Merge de código**: por PR según `mergeStateStatus`: `CLEAN|UNSTABLE|HAS_HOOKS` → merge directo; `DIRTY` → need-input (conflictos); otro (checks pendientes) → `--auto`, y si el repo no lo admite, directo. Si quedó esperando checks: label `relay:merging` y `relay-worker poll` lo termina cuando GitHub mergea (F6 lo pone en un timer). Antes de mergear se guarda la punta de cada rama (`heads`) para la limpieza.
- **Merge de docs**: desde un worktree temporal desapegado en `origin/<base>` (`merge --no-ff` + `push HEAD:<base>`, un reintento si la base se movió); nunca toca el checkout del clon. Después borra la rama de docs en origin.
- **Limpieza**: borra cada worktree de `.worktrees/<T>/` que esté limpio y su rama local solo si su punta está en la base o es la que se mergeó; si no, la deja y lo registra.
- **need-input** guarda el próximo paso (`next = {type: review|fix|merge|followup|docs, round}`): `continue` lo ejecuta (si es un fix después de la última ronda, sube `max` en uno), `merge` mergea con **todos** los hallazgos de la última ronda como pendientes, `takeover` cancela los jobs del ticket, pone `relay:manual` y el loop no sigue más. Un job del loop que termina `failed`/`parked`, un archivo mal formado o un error de gh también terminan en need-input.

## 14. Bot de Telegram (`relay-bot`, iris)

- Dos loops en un servicio `systemd --user` (`Restart=always`):
  - **Entrada**: long-polling `getUpdates` (offset persistido).
  - **Salida**: lee `hc events --label relay=1 --json` y la cola de notificaciones de relay. Eventos útiles (formato verificado): `type=status` con `status.state=blocked`, `kind=question`, `msg`; `type=turn`; fin de terminal.
- **Un grupo por proyecto** (decisión 2026-12-18): `TELEGRAM_CHAT_<ws>` (grupo del proyecto; `-` y `.` del nombre pasan a `_`) y `TELEGRAM_USERS_<ws>` (IDs de usuario autorizados) en `machine.conf` del nodo, no en docs: la lista de quién puede darle instrucciones a un agente con permisos totales la controla el dueño del nodo. Sin grupo → `TELEGRAM_CHAT_ID` (chat personal). El dueño siempre puede responder. Un miembro no autorizado se ignora y el dueño recibe por privado su ID y la línea para autorizarlo. Los replies y botones valen solo sobre mensajes que el bot mandó a ese mismo chat; `/reply`, `/status` y `/logs` en un grupo ven solo tickets de su proyecto. Quién respondió queda en `answer.json`/`answer.md` (`por @usuario`). Con privacy mode (default) el bot solo recibe comandos y replies a sus mensajes, que es todo lo que usa. Si cada miembro tiene su nodo, cada nodo corre su bot y todos pueden estar en el mismo grupo.
- **Seguridad:** ignora todo chat que no sea `TELEGRAM_CHAT_ID` ni un `TELEGRAM_CHAT_<ws>`; en grupos, todo usuario fuera de la lista; allowlist de comandos; argumentos validados por regex (`TICKET=^[A-Z][A-Z0-9]+-[0-9]+$`, repo ∈ alias, agente ∈ adaptadores instalados ∩ `ALLOWED_AGENTS`); nunca texto libre a una shell.

| Entrada | Acción |
|---|---|
| Reply a una pregunta / botón de opción | `relay reply <T> "<texto>"` |
| `/dispatch <T> [agent]` | encola `implement` (la rama de docs con la spec ya en origin; el workspace se deduce de eso o del grupo) |
| `/status` | `relay status --remote` resumido |
| `/reply <T> <texto>` | igual que reply |
| `/review <T> continue\|merge\|takeover` | `relay review …` |
| `/sync` | `relay sync` en los workspaces de iris (en el remoto, sync no toca el checkout de los clones) |
| `/logs <T>` | `hc read iris/<t> --lines 30` |

Mensajes salientes: pregunta (con opciones), listo para probar, mergeado, need-input, job fallido, `blocked` no reconocido, turno terminado sin `relay finish`.

**Implementación (F3):** la salida no lee `hc events`: el worker ya detecta todo, así que escribe cada notificación en `notify/` y el loop de salida del bot las envía y borra (reintenta si no hay red; descarta si Telegram rechaza). Una pregunta sale con un botón por opción (`callback_data = a|<ask_id>|<i>`); `bot/msgmap.json` asocia el mensaje con la pregunta para aceptar *replies* y para editarlo cuando se resuelve ("→ respondida (telegram): …", "→ respondida en la ventana", "→ sin respuesta: estacionado"). El token viaja a curl en un archivo de config (`-K`), nunca en argv. Comandos v1: `/status`, `/reply`, `/logs`, `/help`, `/review` (F5); `/dispatch` y `/sync` (F7, vía `relay-worker dispatch|sync`; `/dispatch` busca en los workspaces del nodo el docs cuya rama `<tipo>/<T>` en origin tiene `tickets/<T>/spec.md`, valida el agente contra los instalados y `ALLOWED_AGENTS`, y encola con `ORIGIN=bot`). El aviso de need-input sale con tres botones (Otra ronda · Mergear + tickets · Lo tomo yo). Setup: `relay-bot chat-id` (muestra quién le escribió al bot), `relay-bot test`, `./install.sh --node remote --bot` (unidad `systemd --user`, `Restart=always`).

## 15. Skills

Una sola fuente en `relay/skills/` (formato `SKILL.md`, común a ambos agentes); `install.sh` crea symlinks en el `AGENT_SKILLS_DIR` de cada adaptador instalado. Los prompts invocan skills por texto ("usá la skill X"), nunca con slash commands propios de un agente. Las instrucciones de proyecto se escriben una vez en `AGENTS.md` y el adaptador declara si necesita un alias (Claude: `CLAUDE.md` → `@AGENTS.md`).

| Skill | Uso | Contrato |
|---|---|---|
| `relay-protocol` | Siempre | No adivinar negocio: pregunta nativa si el agente la tiene y hay opciones, si no `relay-ask`, y terminar el turno. Ante `prompt park`: question.md + WIP + `relay finish parked`. Commits atómicos con `<T>`. Nunca abrir PR. Terminar con `relay finish`. No tocar `.env`. Respetar `VALIDATION_LEVEL`. |
| `relay` | Sesión interactiva con el dev (local) | D13. Marco, no metodología: entender (con las skills propias del agente) → tickets en el tracker (crea los que faltan, actualiza los existentes sin borrar aportes ajenos ni tocar estado o responsable) y spec por ticket (`relay init --spec`, mínimo título, Contexto, Alcance y Criterios de aceptación) → dónde se implementa (acá con `relay branch` + `relay finish`, en el server con `dispatch`, o después con `--no-checkout --push`) → mover el trabajo (`init --adopt`, `pack-context --owner remote` + `switch-remote --self`, `switch-local --no-agent`) → `relay pr` solo con OK explícito. Reemplaza a la `relay-spec` prevista. |
| `relay-handover` | `switch-*` | Llama `relay pack-context` y redacta `handover.md`: Trabajo completado · Decisiones técnicas (con porqué) · Estado WIP · Problemas abiertos · **Immediate Next Steps**. ~150 líneas máx. |
| `adversarial-review` | Reviewer self | Diff vs `spec.md` (criterio por criterio), validación, bugs, regresiones. Formato §13.1. BLOCKER = rompe algo o contradice la spec sin salida sin el humano; MAJOR = criterio incumplido o bug real; MINOR = calidad/consistencia. |
| `pr-resolve-comments` | Fixer | Último review (marcador relay o comentarios humanos) → corrige MAJOR/MINOR → valida → push → responde `<!-- relay-fix -->`. No toca BLOCKERs. |
| `followup-tickets` | Tras la ronda final con MINOR | §13.6. |

## 16. Notificaciones

| Dónde | Mecanismo |
|---|---|
| Ventana (Mac) | Nativo de herdr-app: sonido + toast cuando un agente queda `blocked` o termina sin que lo estés mirando. Configurable en `settings.json → sounds`. |
| Celular | `relay-bot` (solo jobs de iris). |
| Log | `~/.local/state/relay/logs/relay.log` en cada nodo (rota con `relay gc`). |

## 17. Recursos

iris: 15 GB RAM, 4 cores. `MAX_WORKERS=2` por defecto; review y fix ocupan slot. Antes de levantar la app, el job verifica que no haya otra `app-*` viva y la baja si es de otro ticket.

## 18. Resultados del spike F0 (2026-12-18)

| # | Verificación | Resultado |
|---|---|---|
| V0 | Herramienta | Es **herdr-app 0.1.21 + herdr-core `hc` 0.1.23**, no el TUI `herdr`. La Mac ya tiene a iris como máquina hc conectada. |
| V1 | Terminal lanzada por script aparece en vivo en la ventana | ✔ Tanto `hc run` desde iris como `hc run --on iris` desde la Mac, con label `herdr.space`, aparecen como tabs nuevas. |
| V2 | Agente interactivo con prompt inicial | ✔ `hc run --bg … claude --dangerously-skip-permissions "<tarea>"`; la tarea sobrevive a los diálogos. Codex requiere `--no-daemon`. |
| V3 | Notificaciones | ✔ Nativas de herdr-app (sonido + toast en blocked/done). No hay comando CLI de notificación; no hace falta. |
| V4 | Control remoto desde la Mac | ✔ `hc get/read/send/keys iris/<t>` (~20 ms). `hc exec --on iris` para comandos. |
| V5 | Timeout de tools para preguntas | ✔ Resuelto por diseño: `relay-ask` no bloquea; Claude usa `AskUserQuestion` (detectado como `blocked/question` con texto y opciones). Respuesta en caliente verificada con `keys` + `send --force`. |
| V6 | MCP del tracker en iris | ✔ Claude en iris tiene conectado el MCP del tracker. |
| V7 | Resume con contexto | ✔ `claude --resume <id> "<prompt>"` recordó la respuesta previa. `--session-id <uuid>` permite asignar el id de antemano. |
| V8 | Skills de Codex | ✔ Existe `~/.codex/skills/` en iris. |
| — | Diálogos de arranque | ⚠ Ver §8.4: dos no los detecta hc (bypass de Claude, trust de Codex) → auto-trust por pantalla + pre-configuración. |
| — | Codex y preguntas | ⚠ Si Codex pregunta en texto, termina el turno en `done` (indistinguible) → `relay-ask` obligatorio. |
| — | Red | ⚠ Corte SSH de ~24 min a iris durante el spike. Los comandos de relay desde la Mac deben fallar rápido y ser reintentables; los jobs remotos no dependen de la conexión. |

**Pendientes (se verifican al implementar la fase que los usa):**

| # | Verificar | Fase | Si falla |
|---|---|---|---|
| V9 | Pre-confiar `<WORKSPACES_ROOT>` cubre los worktrees (Claude y Codex) | F2 | ⚠ En el E2E igual apareció un diálogo que auto-trust resolvió (`down enter`), sin registrar cuál. Desde v0.4 el log guarda el estado/mensaje del diálogo. Si es el de confianza: el adaptador pre-confía cada worktree antes de lanzar (`agent_trust_path`). |
| V10 | `codex resume <id> "<prompt>"` interactivo con contexto | F3 | ✔ Mismo `rollout` con el prompt original y el de resume (SBX-2). |
| V11 | `hc label` posterior hace visible una terminal oculta | F2 | relanzar con label al abrir el space · ⚠ F4: `hc ls --json` **no devuelve labels**, así que `set-space` nunca encontraba terminales que etiquetar. Corregido con `hc ls --label k=v` |
| V12 | Elegir opción de `AskUserQuestion` con varias preguntas en un mismo diálogo | F3 | No probado: la skill pide una pregunta por diálogo. |
| V13 | Codex interactivo con cwd fuera de un repo git (`.worktrees/<T>/`) | F2 | ✔ Funciona (E2E ACME-200 con Codex). |
| V14 | ✔ Mitigado: el prompt declara el modo (`relay-ask`, sin UI nativa) y Codex usó `relay-ask` en 4/4 corridas. Antes: Codex mostró una pregunta nativa con opciones (`?` …) pero hc **no** la reportó como `blocked` y Codex siguió, resolviendo con la decisión ya registrada en git. No se sabe si esperó respuesta. | F3 | `relay-ask` sigue obligatorio para Codex; verificar en F3 cómo se comporta esa UI bajo hc. |

## 19. Fases de implementación

| Fase | Entregable | Criterio de salida |
|---|---|---|
| ~~F0~~ | Spike | ✔ §18 |
| ~~F1~~ | `lib/{common,config,workspace,git,gh}`, `relay setup/init/branch/sync/status` (local), `install.sh`, 38 tests bats + shellcheck | ✔ 2026-12-18 · pasa en macOS (bash 5.3) y en iris (Linux) |
| ~~F2~~ | ver fila siguiente | ✔ 2026-12-18 · 71 tests (fakes de hc/herdr-app/agente) + E2E real: ACME-200 en un proyecto real implementado por Claude en iris, visto en vivo en herdr-app, pregunta de negocio respondida desde la ventana, tests del proyecto 1163/1163, `relay finish ok` pusheó `feat/ACME-200` |
| F2 | `lib/{queue,hc,agents}`, `relay-worker`, `dispatch`, `finish`, `view`, prompts, `relay-protocol`, auto-trust | Un ticket real se implementa en iris y se ve en vivo desde la Mac |
| F3 | Preguntas (`AskUserQuestion` + `relay-ask`), `reply`, park/resume, `relay-bot` + systemd | Pregunta respondida en caliente desde Telegram y desde la Mac; timeout → parked → reply → resume con contexto · ✔ 2026-12-18 · 98 tests (fakes de hc, agente y API de Telegram) + E2E en sandbox (§19.2) |
| F4 | `switch-remote/local`, `pack-context`, `relay-handover`, WIP | Ida y vuelta Mac↔iris sin perder cambios ni contexto · ✔ 2026-12-18 · 109 tests (dos "máquinas" con hc falsos separados) + E2E real en sandbox (§19.3) |
| F5 | `relay pr`, loop self, `adversarial-review`, `pr-resolve-comments`, `followup-tickets`, `merge()`, need-input | PR de prueba recorre LGTM, MINOR→tickets, MAJOR→need-input · ✔ 2026-12-19 · 123 tests (gh falso, loop completo con agente falso por rol) + E2E real con GitHub (§19.4) |
| F6 | Modo other + `relay-poll.timer` | Review humano real dispara fix y merge · ✔ 2026-12-21 · 129 tests (reviews de personas en el gh falso) + E2E real con un revisor del equipo (§19.6) |
| F7 | Hardening: `relay gc` (rotación y retención), `relay doctor`, recuperación de jobs colgados, `/dispatch` y `/sync` en el bot, guía de uso (`docs/usage.md`) | `relay doctor --remote` sin problemas en Mac e iris; un job sin worker se cierra solo; gc limpia el estado sin tocar lo vivo · ✔ 2026-12-21 · 139 tests |
| F9 | Flujo interactivo (D13): skill `relay`; `init --spec/--no-checkout/--adopt/--push`, `relay spec`, `branch` sin repos, `switch-remote --self`, nota de agentes en `relay setup` | Desde una sesión de Claude en un workspace real: idea → ticket en Jira + spec → implementación local o en iris → PR, sin que el dev escriba comandos ni la spec a mano |
| F8 | Economía: costo por job, niveles de modelo/esfuerzo, cascada, experimento de índice de código (§19.5) | Cada job registra tokens, costo y nivel; un ticket marcado `effort: low` corre con el nivel barato y escala solo si el review encuentra MAJOR o el fix falla |

## 19.1 Aprendizajes de F2 (E2E real)

- **Multi-repo (v0.5), E2E con Codex sobre ACME-200**: `dispatch` sin repo; el worker **movió** los worktrees del layout anterior a `.worktrees/ACME-200/`, armó un worktree por cada repo (cms, frontend, infra) y Codex trabajó desde ese directorio (no es repo git: V13 ✔). Sesión descubierta por `rollout-*.jsonl`. `finish` publicó solo frontend y docs; cms e infra quedaron sin rama en origin. Codex actualizó `spec.md` con la decisión y los repos afectados.
- **Un repo cuenta como tocado** si tiene commits sobre la base aunque sean de un job anterior: el re-push es un no-op. Es correcto ("repos con trabajo del ticket"), y es lo que `relay pr` va a usar.

- **Pregunta en la ventana**: Claude usó `AskUserQuestion`; el worker la registró (`blocked/question` con el texto y opciones) y el humano la respondió en la tab de herdr-app. El agente siguió en caliente. Confirma D1 sin Telegram.
- **Dependencias del worktree**: un worktree nuevo no tiene `node_modules`; el agente lo resolvió solo y corrió la suite (1163 tests). Pendiente evaluar `WORKTREE_SETUP_CMD` en project.conf (p. ej. `npm ci`) para no depender del criterio del agente ni repetir instalaciones.
- **Validación vacía**: con `VALIDATE_*` vacío, `relay finish` avisa y no valida. Para el review loop (F5) conviene que cada proyecto lo defina.
- **Ruido de push**: GitHub imprime "Create a pull request…" en cada push nuevo; desde v0.5 `git_push_branch` lo filtra conservando el código de salida (antes un pipe lo perdía).
- **Carrera finish/exit**: si el agente corría `relay finish` y salía entre dos lecturas del supervisor, el job se marcaba fallido. Corregido: ante una terminal terminada se relee el estado (test de regresión con 5 cierres rápidos). Era la inestabilidad vista una vez en F2.

## 19.2 Aprendizajes de F3 (E2E en sandbox)

Sandbox en iris (`sbx`: docs + app con remotes bare locales, sin GitHub), tickets SBX-1…7:

| Caso | Agente | Resultado |
|---|---|---|
| Pregunta nativa → `relay reply` desde la Mac (opción) | Claude | ✔ `keys down enter`, implementó USD, terminal cerrada |
| `relay-ask` → timeout → park → reply en frío → `codex resume` | Codex | ✔ question.md con contexto y opciones; resume con la misma sesión (V10) |
| Pregunta nativa → timeout → park → reply en frío → `claude --resume` | Claude | ✔ |
| Respondida en la ventana | Claude / Codex | ✔ `window` (Codex tras el arreglo de abajo) |
| Pregunta en el grupo de Telegram del proyecto → botón desde el celular | Claude | ✔ SBX-8: respondida en 19 s por @usuario, mensaje editado, commit en ARS |

- **Corte de conexión de ~15 min** durante la prueba: iris siguió sola (las preguntas vencieron y los tickets se estacionaron); al volver, `relay reply` los retomó. Confirma que los jobs no dependen de la Mac.
- **hc no incrementa `turn` en Codex** cuando recibe input: la respuesta en la ventana de `relay-ask` se detecta por "estaba esperando y volvió a trabajar sin entrega de relay".
- **`read` con IFS=TAB junta campos vacíos** (TAB es espacio para bash): el estado de hc usa `\x1f`.
- Sin diálogos de arranque en worktrees nuevos: el pre-trust de `install --agents` alcanza (V9).

## 19.3 Aprendizajes de F4 (E2E Mac ↔ iris en sandbox)

Sandbox `sbx` clonado también en la Mac (origin por ssh a los remotes bare de iris), Claude en ambos nodos:

| Caso | Resultado |
|---|---|
| SBX-9: `relay resume` local → `switch-remote` con el agente trabajando | ✔ handover del agente con commits, decisiones y próximos pasos; iris retomó desde el handover y cerró `finished` |
| SBX-11: iris con una pregunta nativa pendiente y 3 archivos sin commitear → `switch-local` | ✔ pregunta `closed`, `esc`, handover en 12 s, WIP en `relay-wip`, job `switched`; en la Mac el WIP quedó sin commitear y el agente local siguió (volvió a preguntar) |
| SBX-11: agente local bloqueado en la pregunta, con WIP → `switch-remote` | ✔ iris restauró el WIP, preguntó de nuevo, `relay reply SBX-11 2` desde la Mac, commit y `finished` |

- **Los agentes son rápidos**: tareas chicas terminan antes de que el humano cambie de máquina (SBX-9 cerró con `finish ok`, SBX-10 terminó antes del switch). El WIP real aparece sobre todo cuando el agente espera una respuesta o se lo interrumpe.
- **`hc ls` en la Mac lista también las terminales de iris** (`iris/tN`): sin filtrar, `switch-local` creía que ya había un agente local. Las búsquedas de relay ignoran direcciones con `máquina/`.
- **El diálogo de `AskUserQuestion` cambió** (Claude 2.1.33x en la Mac): descripciones bajo cada opción y una opción "Chat about this" **después** de "Type something". `agent_answer_native` ya no asume que "Type something" es la última.
- Una vez, iris reportó `blocked (permission)` con bypass activo y se resolvió solo; no se pudo ver cuál era. Pendiente de observar.
- **Procesos huérfanos** (visto el 2026-12-19): un `price_tests.sh` que Claude corrió en SBX-11 con un loop infinito sobrevivió al cierre de la terminal en el switch y estuvo ~22 h al 100 % de un núcleo. Desde entonces el worker, al cerrar la terminal de un job (fin, park, switch antes del checkpoint) y antes de lanzar un job nuevo del ticket, termina los procesos del usuario con `RELAY_JOB_ID=<job>` (o `RELAY_TICKET=<T>`) en el entorno (`proc_reap`, `/proc`; TERM y después KILL). El entorno se hereda aunque el agente haga `setsid`; lo lanzado vía `hc` no lo hereda (hc no pasa el entorno), así que los slots y la app no se tocan.

## 19.4 Aprendizajes de F5 (E2E con PRs reales)

Repo privado descartable `relay-sbx-app` en GitHub (docs sigue en los remotes de iris: no lleva PR). Reviewer Codex, fixer y tracker Claude, todo en iris:

| Caso | Resultado |
|---|---|
| SBX-12, implementación "correcta" | Ronda 1 CHANGES: Codex encontró 3 fallas reales (`sed y///` con tildes depende del locale de la máquina). Fix de Claude, ronda 2 LGTM con 1 MINOR → merge → followup creó SBX-14 → docs a main → limpieza. ~3 min, sin intervención |
| SBX-13, un criterio incumplido a propósito, `MAX_REVIEW_ROUNDS=1` | Codex marcó ese criterio y 3 problemas más (MAJOR) → need-input con botones → "Mergear + tickets" desde Telegram → merge → 4 hallazgos agrupados por tema en SBX-15/16/17 |

- **`gh pr edit` falla en gh ≤ 2.4x** (iris tiene 2.46) desde que GitHub deprecó Projects classic: labels, body y reviewers se editan por la API REST (`gh api`). El fake de tests hace fallar `pr edit` para que no se vuelva a usar.
- **Mensajes para humanos**: la primera versión mandaba líneas del log como respuesta a un botón y el merge tardaba ~17 s sin señal, así que el humano volvió a tocar y recibió un error. Ahora el aviso se edita al tocar (sin botones, "→ Mergear + tickets (@usuario). Procesando…"), la respuesta es una sola línea con el resultado y los avisos por paso dicen qué pasó ("🔎 review ronda 1/2 — CHANGES: …", "📝 tickets de seguimiento creados — …").
- El reviewer tarda < 1 min en tickets chicos; el loop completo con merge, ~3 min.
- `relay-bot` es un loop de bash: después de actualizar relay en el nodo remoto hay que reiniciar el servicio.
- Sin probar en real: "Otra ronda" desde Telegram (cubierto por tests), auto-merge con checks requeridos (cubierto por tests; el timer de `poll` llega en F6).

## 20. Fuera de alcance (v1)

Worktrees en la Mac · Telegram para agentes locales · más de un nodo remoto · GitHub App / identidad bot · webhooks.

## 19.5 F8 — Economía (propuesta, 2026-12-19)

Surgió del análisis de Jev (`docs/jev.md`): casi todo lo que Jev podría decidir en el flujo ya lo hacen bien los agentes, y el gasto grande son los tokens de Claude y Codex. Lo que sí vale, sin Jev:

1. **Costo por job**: `jobs/<id>/usage.json` con tokens de entrada/salida/caché, costo estimado, modelo y nivel. Claude: `usage` de la sesión JSONL; Codex: contadores del rollout. `relay status` y el aviso de fin muestran el costo del ticket (por rol: implement, review, fix, followup). Es la base para decidir todo lo demás.
2. **Niveles de modelo y esfuerzo**: `TIER_<nivel>_<agente>` en `project.conf` (p. ej. `TIER_low_claude="--model sonnet"`, `TIER_high_codex="-c model_reasoning_effort=high"`), que el adaptador suma a `AGENT_EXTRA_ARGS`. El nivel lo elige el humano: `effort: low|normal|high` en el frontmatter de la spec o `relay dispatch <T> --tier <nivel>`; default por rol (`DEFAULT_TIER_<rol>`). Sin configurar, todo queda como hoy.
3. **Cascada por reglas**: si el review de la ronda R tiene MAJOR/BLOCKER o un fix termina `failed`, el siguiente job del ticket sube un nivel (tope `high`). El nivel actual vive en `reviews/<T>.json`. Determinística, sin modelo que la decida.
4. **Experimento: índice de código** (`docs/code-index.md`): codebase-memory-mcp como integración opcional (`install.sh --agents --with codebase-memory`, `CODE_INDEX=cbm`), un índice efímero por worktree del ticket y `detect_changes` en el prompt del reviewer. Se mide con tickets pareados (con y sin índice) usando el costo por job; se queda solo si baja el costo sin empeorar los reviews.
5. Opcional: la skill `typesafe-ai` para proyectos que construyan con Jev (`install.sh --agents --with typesafe`, vendorizada en un commit fijo, revertible).

Descartado por ahora (sobre-ingeniería): verificación, selección de contexto, ruteo y operación con Jev (veredictos en `docs/jev.md`). Se reconsidera si el costo por job muestra un gasto que estas reglas no resuelven.

## 19.6 Aprendizajes de F6 (E2E con un revisor real)

SBX-16 (seguimiento de SBX-13, spec ya en main → `relay init` la reusa) implementado por Claude en iris; `relay pr SBX-16 --reviewer ana` (otra cuenta de GitHub, colaborador del repo):

| Paso | Resultado |
|---|---|
| El revisor pide cambios (review general + comentario en `discount.sh:40`: desborde de 64 bits) | El poll lo tomó en ≤ 2 min, 2 hallazgos `[MAJOR]` → fix de Claude (pasó el cálculo a `bc`) en ~1 min → respuesta por ID en el PR, review pedido de nuevo, `relay:waiting-review` |
| El revisor deja un comentario y después aprueba | Merge del PR en ≤ 1 min, docs a main, limpieza del ticket |

- **El revisor puede ser una herramienta**: El revisor usó un bot de Codex propio; sus reviews traen comentarios HTML ocultos (`<!-- relay-review:v1 … -->`). relay los quita de los hallazgos (el marcador de relay solo vale a principio de línea, así que no había riesgo de confusión, pero ensuciaba).
- **`/pulls/N/reviews/<id>/comments` no trae `line`** en GitHub real (el fake sí lo tenía): los comentarios salían como `archivo:?`. Ahora salen de `/pulls/N/comments` filtrados por `pull_request_review_id`.
- **Una aprobación con texto también es input**: El revisor aprobó escribiendo "queda como seguimiento la regresión con notación científica". La primera versión mergeó sin pendientes y la nota se perdió. Ahora el texto de la aprobación pasa a `[MINOR]` y va a followup.
- El label `relay:waiting-review` quedaba puesto después del merge; ahora se quita al cerrar.
- Latencia total dominada por el timer (5 min): del pedido de cambios al fix pusheado ~3 min; de la aprobación al merge ~1 min.
