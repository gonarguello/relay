Pausá lo que estás haciendo: el ticket {{TICKET}} pasa a {{TARGET}}, donde otro agente lo va
a continuar a partir de lo que dejes escrito.

Usá la skill `relay-handover`:

1. Ejecutá desde {{TICKET_DIR}}: `relay pack-context` (te da el estado de cada repo y la nota
   del humano).
2. Escribí {{HANDOVER}} siguiendo la skill.
3. Ejecutá: `relay pack-context --done`.

No commitees, no pushees y no sigas con la tarea: relay guarda todo (incluido lo que no
commiteaste) apenas termines.
