Usá la skill `relay-protocol` durante toda la tarea.

Retomás el ticket {{TICKET}}{{JOB_REF}}: {{REASON}}

{{LAYOUT}}
- Documentación del ticket: {{TICKET_DOCS}}/ — leé spec.md{{EXTRA_DOCS}}.
- Nivel de validación: {{VALIDATION_LEVEL}}.
- Preguntas al humano: modo `{{QUESTION_MODE}}` (ver la skill; con `relay-ask` no uses la UI nativa de preguntas).

Si handover.md existe, seguí desde sus "Immediate Next Steps". Revisá el estado de cada repo
(`git status`, `git log --oneline -5`): puede haber cambios sin commitear que dejó quien
trabajó antes; son parte del trabajo, no los descartes. Continuá la tarea de spec.md hasta
cumplir sus criterios de aceptación.

Al terminar ejecutá, desde {{TICKET_DIR}}: `relay finish ok "<resumen de una línea>"`.
Si no podés seguir: `relay finish failed "<motivo>"`.
