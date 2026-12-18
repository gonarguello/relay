---
name: relay-protocol
description: Reglas de trabajo para un agente que implementa un ticket dentro de relay (spec.md en docs, worktree por ticket, preguntas al humano y cierre con `relay finish`). Usar siempre que el prompt pida esta skill o mencione relay, RELAY_TICKET o `relay finish`.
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

## Mientras trabajás

- Trabajá solo en el directorio del worktree que te indicaron y en la rama del ticket.
- Commits atómicos con el ticket en el mensaje: `feat(ABC-12): …`, `fix(ABC-12): …`.
- No toques `.env`, secretos ni configuración local de la máquina.
- No hagas push a la rama base, no reescribas historia publicada (`push --force`) y
  **no abras pull requests**: eso lo hace el humano con `relay pr`.
- No inicies otros agentes salvo que el prompt te lo pida explícitamente.
- Corré las validaciones del proyecto mientras avanzás; los comandos largos (tests, builds)
  ejecutalos con un timeout amplio.

## Si algo de negocio es ambiguo

No adivines. Una decisión de negocio (reglas, textos, montos, permisos, comportamiento
visible) la toma el humano.

- Si tu herramienta tiene una forma nativa de preguntar al usuario con opciones, usala con
  una sola pregunta concreta y opciones claras (más "otra").
- Si no la tiene, escribí la pregunta como tu último mensaje (contexto breve, la pregunta,
  las opciones que ves y tu recomendación) y terminá tu turno sin hacer nada más.

Las decisiones técnicas internas sí las tomás vos: dejalas explicadas en los commits.

## Al terminar

Ejecutá desde el worktree:

```sh
relay finish ok "<resumen de una línea>"
```

`relay finish ok` valida según el nivel configurado, commitea lo que quede, y pushea código
y docs. Si la validación falla, el comando sale con error y **no** cierra: corregí y volvé a
ejecutarlo. No lo esquives.

Si no podés completar la tarea (bloqueo técnico, falta acceso, la spec se contradice):

```sh
relay finish failed "<motivo concreto y qué haría falta>"
```

Después de `relay finish` no sigas trabajando: el humano revisa y decide el próximo paso.
