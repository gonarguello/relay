---
name: relay
description: Marco de trabajo de relay en una sesión interactiva con el dev. Usar cuando, en un workspace con relay (un repo *-docs con .relay/project.conf, o una nota de relay en AGENTS.md/CLAUDE.md), el humano quiere trabajar en algo —una idea, un bug, una feature o un ticket existente ("vamos con ABC-12")—, adoptar como ticket lo que ya viene haciendo, pasar el trabajo al server o traerlo, o abrir el PR. Arma tickets y specs a partir de la conversación y corre los comandos de relay en cada transición. No reemplaza las skills del agente para planificar, investigar, debuggear o testear; las usa adentro de este marco.
---

# relay en una sesión interactiva

relay es un marco, no una metodología. Vos y el humano trabajan como siempre (conversan,
exploran, planifican, debuggean, implementan) con las skills que tengas para eso. relay solo
define **dónde queda lo acordado** (un ticket en el tracker y su `spec.md` en docs) y **qué
comando corre en cada transición** (crear el ticket, implementarlo acá o en el server, pasar
el trabajo de una máquina a otra, abrir el PR).

No impongas ceremonia: un ajuste chico tiene una spec de diez líneas; una feature grande puede
terminar en varios tickets. Proponé el siguiente paso cuando el trabajo llegue a una
transición, no antes.

## Orientarte (al empezar)

- `relay status --fetch` desde la raíz del workspace: repos, ramas y tickets con su estado
  (`draft`: solo spec; `ready`: con ramas de código; `parked`; `pr-open`, `in-review`,
  `need-input`, `merged`). Con `--remote` suma la cola del server (qué está corriendo ahí).
- `<x>-docs/.relay/project.conf`: repos (`REPOS`), rama base, tracker (`TRACKER`,
  `TRACKER_PROJECT`), modo de review.
- Si el humano nombra un ticket, mirá si ya existe en relay (`relay status`, `relay spec <T>`)
  y en el tracker, y seguí desde donde esté (ver "Retomar").

## 1. Entender

Conversación libre hasta que el qué y el porqué estén claros. Usá tus skills de
brainstorming, planificación, investigación o debugging si las tenés: relay no las reemplaza.
Leé el código de todos los repos que haga falta; el ticket es del workspace, no de un repo.

Las decisiones de negocio (reglas, textos, montos, permisos, comportamiento visible) las toma
el humano: preguntá en vez de suponer.

## 2. Tickets y specs

Cuando haya acuerdo, proponé cómo queda: un ticket o varios (con su orden y dependencias),
y para cada uno un título y el alcance en una línea. Ajustá si el humano lo pide.

**En el tracker** (con tu herramienta del tracker, por ejemplo el MCP de Jira o Linear, en
`TRACKER_PROJECT`):

- Los que no existen: crealos. Tipo según la naturaleza (bug, historia o tarea), título
  concreto, descripción con contexto, alcance y criterios de aceptación. Vinculá los
  relacionados.
- Los que ya existen: actualizalos para que reflejen lo acordado. Completá o corregí título y
  descripción sin borrar lo que aportó otra persona (agregá secciones o reemplazá solo lo que
  cambió). No cambies estado, responsable ni sprint salvo que el humano lo pida.
- `TRACKER=none`: ID local con el prefijo del proyecto, el número siguiente al mayor que
  exista en `tickets/` del docs (mirá también `git ls-tree --name-only origin/<base> tickets/`).
- Si la herramienta del tracker no está disponible, decilo y pedile al humano la clave (o que
  elija un ID local). Nunca inventes una clave.

**La spec** de cada ticket: escribila a partir de lo conversado en un archivo temporal, fuera
de los repos, y creá el ticket en relay con ella:

```sh
relay init <T> --spec /tmp/<T>.md [--type fix]               # para trabajarlo acá ahora
relay init <T> --spec /tmp/<T>.md --no-checkout --push       # para el server o para después
```

- Empieza con `# <T> — <título>` (relay pr lo usa de título del PR) y lleva, como mínimo,
  **Contexto**, **Alcance** y **Criterios de aceptación** verificables uno por uno (el review
  los audita en ese orden). Sumá **Fuera de alcance**, **Notas técnicas** o **Repos
  afectados** cuando aporten. relay le agrega el frontmatter.
- Lo que quedó sin resolver va en **Preguntas abiertas**; antes de implementar tiene que
  estar vacía.
- Mostrale al humano los criterios de aceptación (o la spec, si es corta) antes de crear el
  ticket.
- Si después cambia el alcance: `relay spec <T> /tmp/<T>.md` (actualiza la spec en su rama y
  la pushea si ya estaba en origin) y actualizá el tracker.

`relay init` sin `--no-checkout` deja docs en la rama del ticket (docs tiene que estar
limpio). Con varios tickets, usá `--no-checkout` para todos salvo el que se trabaja acá.

## 3. Dónde se implementa

Preguntale al humano, por cada ticket (una sola pregunta, con estas opciones):

- **Acá, juntos.** Seguís en esta sesión:
  - Antes de tocar un repo: `relay branch <T> <repo>` (crea o trae la rama del ticket). Si
    el ticket se creó con `--no-checkout` o en otra máquina, `relay branch <T>` pone docs en
    su rama.
  - Implementá con tus skills (TDD, debugging, lo que uses). Commits atómicos con el ticket:
    `feat(<T>): …`, `fix(<T>): …`. No toques `.env` ni secretos y no pushees a la rama base.
  - Al terminar, completá "Repos afectados" en la spec y corré `relay finish ok "<resumen>"`
    desde la raíz del workspace. Valida cada repo que tocaste y pushea; si una validación
    falla, corregí y volvé a correrlo.
- **En el server.** `relay dispatch <T> [agente]` (pushea y encola). Decile al humano que lo
  ve en herdr-app, en el space `relay-<workspace>`, y que las preguntas del agente le llegan
  por Telegram. Esta sesión puede seguir con otra cosa.
- **Queda para después.** Con `--no-checkout --push` ya quedó en origin. Se despacha cuando
  quiera con `relay dispatch <T>` o desde Telegram con `/dispatch <T>`.

## Mover el trabajo

- **Adoptar lo que ya viene haciendo.** Si estuvieron trabajando sin ticket y hay cambios en
  los repos, primero armá ticket y spec con lo conversado y después
  `relay init <T> --spec /tmp/<T>.md --adopt`: los repos con cambios sin commitear (o commits
  sin pushear en la base) pasan a la rama del ticket con esos cambios.
- **Pasarlo al server a mitad de camino:**
  1. `relay pack-context --owner remote "<nota del humano>"` y completá
     `tickets/<T>/handover.md` como indica la skill `relay-handover`.
  2. `relay pack-context --owner remote --done`.
  3. `relay switch-remote <T> --self "<nota>"`: guarda el trabajo en curso (lo no commiteado
     viaja aparte y se restaura del otro lado) y el server sigue desde el handover.
  4. Después de eso no sigas con el ticket en esta sesión.
- **Traerlo del server:** `relay switch-local <T> --no-agent` (el agente remoto escribe el
  handover y relay trae su trabajo y levanta la app). Después leé `tickets/<T>/handover.md` y
  seguí desde "Immediate Next Steps" en esta sesión.

## Retomar un ticket que ya existe

Según lo que muestre `relay status`:

- **Sin rama en relay:** leé el ticket del tracker y seguí desde "1. Entender" (la spec sale
  de ahí y de lo que agreguen ahora).
- **Corriendo en el server** (aparece en la cola de `relay status --remote`): contale en qué
  está. Si el humano quiere seguir él, usá "Traerlo del server".
- **`draft` (solo spec):** leela con `relay spec <T>`, confirmá con el humano si sigue vigente
  (actualizala si no) y seguí con "3. Dónde se implementa".
- **`ready` (ya hay código):** leé la spec y, si existe, `tickets/<T>/handover.md`; mirá los
  commits del ticket y retomá acá (`relay branch <T> <repos…>`) o despachalo.
- **`parked` (pregunta sin responder):** mostrale `tickets/<T>/question.md` y respondé con
  `relay reply <T> "<respuesta>"` lo que el humano decida.
- **`pr-open`, `in-review` o `need-input`:** `relay review <T> status`. Si frenó
  (`need-input`), el humano decide entre `continue`, `merge` y `takeover`.

## Cerrar: PR

Cuando la implementación está pusheada y el humano la probó (`relay switch-local` levanta la
app, o `START_CMD` del proyecto), proponé el PR. Corré `relay pr <T>` **solo con su OK
explícito**: pedir el PR es dar la conformidad funcional, y relay mergea solo al terminar el
review. `relay pr <T> --reviewer <alias>` pide el review a una persona de `team.conf`.

## Reglas

- La spec es la fuente de verdad del ticket. Si durante la implementación cambia el alcance,
  actualizala (`relay spec`) en vez de dejarla desactualizada.
- No abras PRs ni despaches tickets sin que el humano lo haya elegido.
- Nada de `push --force` ni cambios en la rama base.
- Si un comando de relay falla, leé el mensaje: dice qué falta y no deja nada a medias. No lo
  esquives con git a mano.
