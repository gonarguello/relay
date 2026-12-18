Usá la skill `relay-protocol` durante toda la tarea.

Retomás el ticket {{TICKET}} (job {{JOB_ID}}) después de una pausa.

- Directorio del ticket: {{TICKET_DIR}} (estás parado acá). Contiene un worktree por repo,
  todos en la rama {{BRANCH}}:
  - docs: {{DOCS_REPO}}/
  - código: {{REPOS}}
- Documentación del ticket: {{TICKET_DOCS}}/ — leé spec.md{{EXTRA_DOCS}}.
- Nivel de validación: {{VALIDATION_LEVEL}}.
- Preguntas al humano: modo `{{QUESTION_MODE}}` (ver la skill; con `relay-ask` no uses la UI nativa de preguntas).

El humano respondió la pregunta pendiente: está en answer.md (la pregunta, en question.md).
Si handover.md existe, seguí desde sus "Immediate Next Steps". Revisá el estado de cada repo
(`git status`, `git log --oneline -5`) y continuá la tarea de spec.md hasta cumplir sus
criterios de aceptación, aplicando la respuesta.

Al terminar ejecutá, desde {{TICKET_DIR}}: `relay finish ok "<resumen de una línea>"`.
Si no podés seguir: `relay finish failed "<motivo>"`.
