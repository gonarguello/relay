Usá la skill `followup-tickets` durante toda la tarea.

Los PRs del ticket {{TICKET}}{{JOB_REF}} ya están mergeados:
{{PR_LIST}}

{{LAYOUT}}
- Spec del ticket: {{TICKET_DOCS}}/spec.md
- Hallazgos pendientes: {{PENDING}} — el detalle está en {{REVIEW_FILE}} (y las respuestas del
  fixer en los fix-*.md de la misma carpeta).
- Tracker: `{{TRACKER}}` (proyecto en el tracker: {{TRACKER_PROJECT}}) · prefijo para IDs locales: {{TICKET_PREFIX}}-<n>.

Tarea:
1. Si hay pendientes, agrupalos por tema y creá un ticket de seguimiento por grupo, según la
   skill (con tracker: en el tracker; con `none`: IDs locales). Escribí la spec de cada uno en
   {{DOCS_DIR}}/tickets/<NUEVO>/spec.md.
2. Escribí {{FOLLOWUPS_FILE}} con la lista de tickets creados (formato de la skill).
3. {{TRANSITION}}

No toques los repos de código. Al terminar ejecutá, desde {{TICKET_DIR}}:
`relay finish ok "<tickets creados>"`. Si no podés: `relay finish failed "<motivo>"`.
