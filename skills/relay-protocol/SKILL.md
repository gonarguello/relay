---
name: relay-protocol
description: Reglas de trabajo para un agente que implementa un ticket dentro de relay (spec.md en docs, un directorio por ticket con un worktree por repo, preguntas al humano con relay-ask y cierre con `relay finish`). Usar cuando el prompt de relay pida esta skill o mencione RELAY_TICKET o `relay finish` (un agente lanzado por relay). En una sesión interactiva con el humano, la skill es `relay`.
---

# Protocolo de relay

Estás trabajando un ticket que coordina relay. Un humano puede estar mirando tu terminal
en vivo (o no). Lo que dejás en git es lo único que sobrevive: otra máquina u otro agente
puede continuar tu trabajo a partir de eso.

## Antes de empezar

1. Leé `spec.md` del ticket completo. Si existen, leé también `handover.md` (contexto de
   quien trabajó antes) y `question.md` / `answer.md` (dudas ya resueltas).
2. La spec es la fuente de verdad. Lo que está en "Fuera de alcance" no se hace.
3. Revisá el estado del repo (`git status`, `git log --oneline -10`) antes de tocar nada.

## Qué repos tocar

El directorio del ticket tiene un worktree de cada repo del proyecto, todos en la rama del
ticket. Decidir qué repos cambian es parte de tu trabajo:

- Tocá solo los repos que la spec realmente necesita. No hagas cambios "de paso" en otros.
- Antes de cerrar, dejá en `spec.md` → "Repos afectados" la lista final de repos que
  modificaste, con una línea de por qué cada uno.
- Un repo donde no commiteás no se publica: su rama local se descarta sola.

## Mientras trabajás

- Trabajá solo dentro del directorio del ticket y en la rama del ticket.
- Cada repo es un repositorio git independiente: hacé `git add`/`commit` dentro de cada uno.
- Commits atómicos con el ticket en el mensaje: `feat(ABC-12): …`, `fix(ABC-12): …`.
- No toques `.env`, secretos ni configuración local de la máquina.
- No hagas push a la rama base, no reescribas historia publicada (`push --force`) y
  **no abras pull requests**: eso lo hace el humano con `relay pr`.
- No inicies otros agentes salvo que el prompt te lo pida explícitamente.
- Corré las validaciones del proyecto mientras avanzás; los comandos largos (tests, builds)
  ejecutalos con un timeout amplio.

## Si algo de negocio es ambiguo

No adivines. Una decisión de negocio (reglas, textos, montos, permisos, comportamiento
visible) la toma el humano. El humano puede estar lejos: la pregunta le llega al celular.

El prompt te indica el modo de preguntas de tu herramienta:

- Modo `native`: usá tu herramienta nativa para preguntar al usuario, con **una sola
  pregunta por diálogo**, concreta, con opciones cortas (el humano también puede escribir
  otra cosa).
- Modo `relay-ask` (o si no sabés cuál es): **no** uses ninguna UI nativa de preguntas;
  ejecutá:

  ```sh
  relay-ask "<pregunta concreta con el contexto mínimo>" "<opción 1>" "<opción 2>"
  ```

  y **terminá tu turno sin hacer nada más**. La respuesta te llega como un mensaje nuevo
  ("Respuesta del humano a tu pregunta: …").
- Mientras esperás no sigas trabajando en lo que depende de la respuesta.
- Si te piden estacionar el ticket porque nadie respondió, seguí esas instrucciones al pie
  de la letra (`question.md`, WIP commiteado, `relay finish parked`). Cuando llegue la
  respuesta, relay retoma tu sesión con `answer.md`.

Las decisiones técnicas internas sí las tomás vos: dejalas explicadas en los commits.

## Al terminar

Ejecutá desde el directorio del ticket:

```sh
relay finish ok "<resumen de una línea>"
```

`relay finish ok` valida cada repo que tocaste, commitea lo que quede y pushea esos repos y
los docs. Si una validación falla, el comando sale con error y **no** cierra: corregí y
volvé a ejecutarlo. No lo esquives.

Si no podés completar la tarea (bloqueo técnico, falta acceso, la spec se contradice):

```sh
relay finish failed "<motivo concreto y qué haría falta>"
```

Después de `relay finish` no sigas trabajando: el humano revisa y decide el próximo paso.
