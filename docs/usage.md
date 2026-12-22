# Guía de uso de relay

relay lleva un ticket desde la spec hasta el merge repartiendo el trabajo entre tu máquina
(*local*), un server (*remoto*) y agentes de código (Claude Code, Codex). Los agentes corren
en terminales de herdr-core (`hc`) que ves en vivo en herdr-app; el estado viaja por Git.
El diseño y las decisiones están en [design.md](design.md). Esta guía cuenta cómo usarlo.

## 1. Requisitos

| | Local (tu máquina) | Remoto (server Linux) |
|---|---|---|
| bash ≥ 5, git ≥ 2.38, jq | sí (macOS: `brew install bash`) | sí |
| hc (herdr-core) | sí, con la máquina remota agregada (`hc machine ls`) | sí |
| herdr-app | para ver los agentes | no |
| gh autenticado | para `relay pr` | sí (PRs, reviews y merge) |
| flock, curl, systemd | no | sí (cola, Telegram, servicios) |
| Agentes | el que uses en local | los que hagan cada rol (por defecto Claude implementa y corrige, Codex revisa) |

Los agentes corren con `--dangerously-skip-permissions` (Claude) o el equivalente de Codex,
en los dos nodos: relay no los frena a mitad de camino para pedir permisos.

## 2. Instalación

El mismo comando en cada máquina (primero el server, después tu computadora):

```sh
curl -fsSL https://raw.githubusercontent.com/gonarguello/relay/main/get.sh | bash
```

Clona relay en `~/.local/share/relay` y arranca un asistente que pregunta lo necesario:

- **Computadora o server.** Lo detecta (macOS → computadora; Linux sin escritorio → server).
- **Carpeta de tus proyectos** (default `~/Documents/Workspace`).
- **En la computadora:** en qué server trabajan los agentes (las máquinas que conoce `hc`) y si
  ya tiene relay.
- **Agentes:** cuáles encontró y si los prepara (skills de relay y confianza en la carpeta). En
  el server, quién implementa, quién revisa y cuántos trabajan a la vez.
- **En el server:** si relay sigue solo reviews y merges (timer), el bot de Telegram (pegás el
  token de @BotFather, le mandás un mensaje al bot y detecta tu chat solo) y *linger* para que
  los servicios sigan al cerrar la sesión (corre `sudo`, con tu contraseña).

Volver a correrlo es seguro: lo configurado aparece como default. `RELAY_REF=v1.0` antes de
`bash` fija una versión; `RELAY_DIR` cambia dónde queda el código. Para desarrollar, cloná el
repo y corré `./install.sh` desde ahí.

Sin preguntas (scripts): `… | bash -s -- --yes` acepta lo detectado, o con opciones:

| Opción | Qué hace |
|---|---|
| (siempre) | enlaza `relay`, `relay-worker`, `relay-ask` y `relay-bot` en `~/.local/bin`, crea `~/.config/relay/machine.conf` (600) y el estado en `~/.local/state/relay` |
| `--agents` | enlaza las skills de relay en Claude y Codex y marca `WORKSPACES_ROOT` como carpeta de confianza (con backup de cada archivo que toca) |
| `--poll` | (remoto) `relay-poll.timer`: cada `POLL_INTERVAL` revisa reviews de personas y auto-merges, cierra jobs colgados y limpia el estado una vez por día |
| `--bot` | (remoto) servicio `relay-bot` de Telegram |
| `--uninstall` | revierte todo lo anterior; conserva config, estado y backups |

Con opciones, *linger* no se activa solo: `sudo loginctl enable-linger $USER`.

### machine.conf

El asistente lo completa. Para ajustar algo a mano, las claves que más importan:

| Clave | Para qué |
|---|---|
| `NODE` | `local` o `remote` |
| `WORKSPACES_ROOT` | carpeta que contiene los workspaces (default `~/Documents/Workspace`) |
| `REMOTE_MACHINE` | (local) nombre del server en `hc machine ls` |
| `MAX_WORKERS` | (remoto) agentes en paralelo (default 2) |
| `DEFAULT_AGENT`, `DEFAULT_REVIEWER_AGENT`, `DEFAULT_FIXER_AGENT`, `DEFAULT_TRACKER_AGENT` | agente por rol |
| `AGENT_EXTRA_ARGS_<agente>` | argumentos extra (p. ej. modelo) |
| `ASK_TIMEOUT` | segundos que una pregunta espera antes de estacionar el ticket (default 900) |
| `TELEGRAM_*` | ver §6 |
| `RETENTION_DAYS`, `LOG_MAX_KB`, `LOG_KEEP` | limpieza del estado (§7) |

### Verificar

```sh
relay doctor --remote
```

Revisa dependencias, instalación, agentes y skills, la conexión con el server y que tengan
el mismo commit de relay, servicios y Telegram del server, la cola y el mantenimiento. Si lo
corrés dentro de un workspace, también su configuración y tu permiso en cada repo. Sale con 1
si hay problemas (✖); los avisos (⚠) son cosas para mirar.

## 3. Configurar un proyecto

Un workspace es una carpeta con un repo de docs (`<proyecto>-docs`) y los repos de código al
lado:

```
~/Documents/Workspace/acme/
├── acme-docs/        specs, decisiones, reviews y .relay/
├── acme-api/
└── acme-web/
```

```sh
cd ~/Documents/Workspace/acme
relay setup
```

Es un asistente, como el instalador:

1. **Repos:** cuáles de los que están al lado del docs son del proyecto, y la rama base. No
   hace falta decir en qué repos se trabaja cada ticket: el agente los ve todos y decide.
2. **Validación de cada repo:** sugiere el comando según lo que encuentra (`package.json` con
   `lint`/`typecheck`/`test`, `Makefile` con `check`/`test`, `go.mod`, `Cargo.toml`,
   `pyproject.toml`…). Enter acepta, `-` no valida.
3. **App:** cómo se levanta para probarla (opcional).
4. **Review:** agentes, o una persona del equipo por su usuario de GitHub (queda en `team.conf`).
5. **Tickets:** Jira, Linear o ninguno (URL, clave y estado al mergear).
6. **Telegram:** si los avisos del proyecto van a un grupo. Agregás el bot al grupo y mandás
   `/vincular@<bot> <código>`; el server lo registra solo. Se puede hacer después con
   `relay setup --telegram`.
7. **Commit y push** de `.relay/` en la rama base de docs, aunque estés parado en otra rama
   (el server lee la config de `origin`).
8. **Nota para tus agentes:** agrega un bloque en `AGENTS.md` y `CLAUDE.md` de la raíz del
   workspace para que Claude y Codex sepan que ahí se trabaja con relay (skill `relay`). Lo
   que ya tengan esos archivos se conserva.

Volver a correrlo es seguro: lo configurado es el default. Sin terminal, o con `--yes`, genera
la config con lo detectado y no commitea.

`project.conf` (versionado en docs):

| Clave | Para qué |
|---|---|
| `REPOS` | repos de código del proyecto, con un nombre corto para la config (`"acme-api:api acme-web:web"`) |
| `BASE_BRANCH`, `BRANCH_TYPES` | rama base y tipos de rama (`feat fix`) |
| `VALIDATE_MINIMAL`, `VALIDATE_STANDARD`, `VALIDATE_FULL` (o `VALIDATE_<NIVEL>_<alias>`) | comandos que `relay finish ok` corre antes de pushear. Sin ellos no se valida nada |
| `START_CMD`, `START_MODE`, `STOP_CMD` | levantar y bajar la app al cambiar de máquina |
| `TRACKER`, `TRACKER_PROJECT`, `TRACKER_URL_TEMPLATE`, `TRACKER_DONE_STATUS` | Jira o Linear (lo usa el agente de seguimiento) |
| `ALLOWED_AGENTS` | agentes admitidos en el proyecto |
| `REVIEW_MODE` | `self` (review por agentes) u `other` (review de una persona) |
| `MAX_REVIEW_ROUNDS`, `MERGE_METHOD` | rondas de review y forma de merge |

`team.conf`: `alias=usuario_de_github`, una persona por línea (revisores del modo `other`).

## 4. Trabajar con tu agente

Lo habitual es no escribir la spec ni los comandos a mano. Abrí Claude o Codex en la raíz del
workspace y contale en qué querés trabajar, como siempre:

> Quiero que el listado de órdenes se pueda exportar a Excel.

> Vamos con ACME-12: hay que corregir el redondeo del IVA.

Conversan, exploran el código y planifican con las skills que use tu agente; relay no las
reemplaza. Cuando hay acuerdo, la skill `relay`:

1. **Arma los tickets.** Uno o varios, según lo que salió. Crea en Jira o Linear los que no
   existen y actualiza los que ya están (sin borrar lo que escribió otro ni tocar su estado).
2. **Escribe la spec de cada uno** a partir de lo conversado: corta o larga, con los
   criterios de aceptación que después audita el review. Te los muestra y la commitea en la
   rama del ticket.
3. **Te pregunta dónde se implementa:** ahí mismo con vos, en el server (lo ves en herdr-app
   y las preguntas te llegan por Telegram) o más adelante.
4. **Mueve el trabajo** cuando se lo pedís: "pasá esto al server" (escribe el handover y
   sigue en iris), "traelo" (trae el trabajo del server y sigue en tu sesión), o "esto que
   venimos haciendo hacelo ticket" (adopta los cambios que ya tenías).
5. **Abre el PR** solo cuando le das el OK. Pedir el PR es dar la conformidad: el review y el
   merge siguen solos (§4.5).

Lo que sigue son los comandos que usa la skill por debajo. Sirven igual a mano.

### 4.1 Ticket y spec

```sh
relay init ACME-12                                   # rama feat/ACME-12 en docs con la plantilla de la spec
relay init ACME-12 --spec spec.md                    # con la spec ya escrita
relay init ACME-13 --spec otra.md --no-checkout --push   # sin tocar tus checkouts (para el server o para después)
relay init ACME-14 --spec spec.md --adopt            # los cambios que ya tenías pasan a la rama del ticket
relay spec ACME-12 [spec.md]                         # muestra la spec o la reemplaza (y pushea si ya estaba en origin)
relay branch ACME-12 [repo…]                         # trabajarlo acá: docs y los repos indicados en la rama del ticket
```

La spec (contexto, alcance, criterios de aceptación verificables) es lo que el agente
implementa y lo que el review controla.

### 4.1.1 Implementar en tu máquina

Con docs en la rama del ticket (`relay init` sin `--no-checkout`, o `relay branch ACME-12`),
`relay branch ACME-12 api` antes de tocar cada repo. Al terminar, `relay finish ok "resumen"`
desde la raíz del workspace valida los repos que cambiaste y pushea.

### 4.2 Implementar en el server

```sh
relay dispatch ACME-12            # o: relay dispatch ACME-12 codex
```

Pushea las ramas del ticket y encola la implementación. En el server, el agente trabaja en
`.worktrees/ACME-12/` (un worktree por repo), decide qué repos tocar y termina con
`relay finish`, que valida y pushea solo los repos con trabajo.

- Lo ves en herdr-app, en el space `relay-acme` (si lo cerraste: `relay view`).
- `relay status --remote` muestra la cola del server.

### 4.3 Preguntas del agente

Si el agente necesita una decisión de negocio, pregunta y espera. La podés responder:

- en su ventana de herdr-app;
- con `relay reply ACME-12 "USD"` (o el número de la opción);
- en Telegram, con un botón o contestando al mensaje.

Si nadie responde en `ASK_TIMEOUT`, el agente deja la pregunta en `question.md`, guarda su
trabajo y el ticket queda *estacionado*. `relay reply` lo retoma después con la misma sesión.

### 4.4 Cambiar de máquina

```sh
relay switch-local ACME-12 "sigo yo desde acá"   # el agente del server escribe un handover y te trae su trabajo
relay switch-remote ACME-12 "terminá los tests"  # al revés: tu agente local escribe el handover y sigue el server
relay resume ACME-12                              # abre un agente que retoma desde spec y handover
```

Desde una sesión con la skill `relay`, el propio agente escribe el handover
(`relay pack-context --owner remote`) y corre `relay switch-remote ACME-12 --self`; para
traerlo, `relay switch-local ACME-12 --no-agent` y sigue en la misma sesión.

Lo que no estaba commiteado viaja por `origin/relay-wip/<T>` y se aplica del otro lado sin
commitear.

### 4.5 PR y review

```sh
relay pr ACME-12                     # REVIEW_MODE del proyecto
relay pr ACME-12 --self              # review por agentes
relay pr ACME-12 --reviewer ana      # review de una persona de team.conf
```

Abre un PR por repo con trabajo, con links cruzados y a la spec, y arranca el review en el
server:

- **self**: un agente (Codex) revisa contra la spec y escribe hallazgos `[BLOCKER]`, `[MAJOR]`
  y `[MINOR]`; otro (Claude) corrige y responde por ID. Cuando no quedan BLOCKER ni MAJOR, relay
  mergea los PRs y los docs, y los MINOR pendientes pasan a tickets de seguimiento.
- **other**: relay espera el review de la persona (lo revisa cada `POLL_INTERVAL`). Si pide
  cambios, sus comentarios pasan a hallazgos, un agente los corrige y relay le vuelve a pedir
  review. Si aprueba, mergea; el texto de la aprobación, si lo hay, va a seguimiento.

Si el review se traba (se acabaron las rondas, quedó un BLOCKER, un paso falló), el PR queda
con `relay:need-input` y te avisa. Decidís con:

```sh
relay review ACME-12 continue    # otra ronda (o reintentar lo que falló)
relay review ACME-12 merge       # mergear igual; los pendientes van a tickets de seguimiento
relay review ACME-12 takeover    # lo seguís vos a mano
```

o con los botones del aviso en Telegram.

## 5. Estado y sincronización

```sh
relay status            # repos y tickets del workspace con su estado (draft, ready, parked, in-review…)
relay status --remote   # más la cola del server
relay sync              # fetch, base al día, borra worktrees ya mergeados y lista las ramas activas
```

En el server, `sync` nunca toca el checkout de los clones (pueden ser de otro agente): solo
hace fetch y limpia worktrees.

## 6. Telegram (solo el server)

El bot se configura en el asistente del instalador del server: pegás el token de @BotFather y
le mandás un mensaje al bot para que detecte tu chat (`TELEGRAM_BOT_TOKEN` y
`TELEGRAM_CHAT_ID` en `machine.conf`, 600; el token es un secreto).

Un grupo por proyecto (opcional) se vincula desde `relay setup` (o `relay setup --telegram`):
queda como `TELEGRAM_CHAT_<workspace>` en el `machine.conf` del server. Quienes además de vos
puedan responder van en `TELEGRAM_USERS_<workspace>` (IDs): cuando alguien no autorizado
escribe, el bot te manda por privado su ID y la línea para agregarlo. Si cambiás `machine.conf`,
el bot lo recarga solo.

| Comando | Qué hace |
|---|---|
| reply o botón sobre una pregunta | le responde al agente |
| `/status` | jobs en curso y preguntas pendientes |
| `/reply TICKET texto` | responde la pregunta del ticket |
| `/review TICKET continue\|merge\|takeover` | decide un review trabado |
| `/dispatch TICKET [agente]` | implementa el ticket en el server (la rama de docs con la spec ya tiene que estar en origin) |
| `/sync` | fetch y limpieza de worktrees mergeados en el server |
| `/logs TICKET` | últimas líneas de la terminal del agente |
| `/id` | tu ID y el del chat |

En un grupo, los comandos ven solo los tickets de ese proyecto.

## 7. Mantenimiento

| Qué | Dónde o cómo |
|---|---|
| Log de relay | `~/.local/state/relay/logs/relay.log` en cada máquina (rota al pasar `LOG_MAX_KB`) |
| Log de un job | `~/.local/state/relay/jobs/<job>/log` en el server |
| Servicios | `journalctl --user -u relay-bot`, `journalctl --user -u relay-poll` |
| Limpieza | `relay gc` (o `--dry-run`). Borra jobs terminados hace más de `RETENTION_DAYS` días (conserva el último de cada ticket y los de reviews abiertos), reviews cerrados, handovers y notificaciones viejas. En el server corre sola una vez por día |
| Jobs colgados | si el server se reinicia con jobs en curso, el poll los cierra como fallidos y te avisa; seguís con `relay resume <T>` |
| Worktrees viejos | `relay doctor` lista los directorios de ticket sin actividad hace 7+ días; `relay sync` borra los ya mergeados |

Para actualizar relay:

```sh
relay update             # esta máquina: trae lo nuevo y reinstala con las mismas opciones
relay update --remote    # el server (reinicia relay-bot y el timer si estaban)
relay doctor --remote    # confirma que los dos tienen el mismo commit
```

## 8. Problemas comunes

| Síntoma | Qué mirar |
|---|---|
| `dispatch` dice que no puede ejecutar relay-worker en el server | `hc machine ls` (¿conectada?), `relay doctor --remote` |
| El agente no aparece en herdr-app | `relay view` (crea el space y etiqueta los agentes ocultos) |
| Un ticket no arranca aunque está en la cola | `relay doctor --remote`: un job colgado bloquea al ticket hasta que el poll lo cierra (`relay-worker recover` lo hace ya) |
| El review en modo other no avanza | `relay-poll.timer` activo (doctor) y que el review sea de la persona asignada: relay ignora los de otros |
| Telegram no responde | `systemctl --user status relay-bot`, `relay-bot test`; en grupos, que el usuario esté en `TELEGRAM_USERS_<ws>` |
| `relay finish ok` falla | la validación del proyecto falló: el agente corrige y lo vuelve a correr; nada se pushea hasta que pase |
