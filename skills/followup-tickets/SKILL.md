---
name: followup-tickets
description: Crear tickets de seguimiento con los hallazgos pendientes de un review de relay ya mergeado (agruparlos por tema, crearlos en el tracker o con IDs locales, escribir su spec.md y followups.md) y transicionar el ticket original. Usar cuando el prompt pida esta skill.
---

# Tickets de seguimiento (relay)

El ticket ya se mergeó con hallazgos pendientes (normalmente [MINOR]). Que no se pierdan:
cada grupo de pendientes se convierte en un ticket nuevo con su propia spec.

## Pasos

1. Leé los pendientes que indica el prompt en el review (y los fix, por si alguno quedó
   resuelto: esos no van).
2. Agrupalos por tema (mismo módulo o misma clase de problema). Un ticket por grupo; no más
   de 5 tickets.
3. Creá cada ticket:
   - **Tracker `jira` / `linear`**: con tu herramienta del tracker (MCP), en el proyecto
     indicado, tipo Task, título concreto, descripción con los hallazgos (ID, archivo,
     problema, fix sugerido), link al PR y vínculo al ticket original ("relates to"). Usá la
     clave que te devuelve el tracker.
   - **Tracker `none`**: ID local con el prefijo del proyecto: el número siguiente al mayor
     que exista en `tickets/` del repo de docs (mirá también `origin/<base>`: `git ls-tree
     --name-only origin/<base> tickets/`).
4. Por cada ticket, escribí `tickets/<NUEVO>/spec.md` en el repo de docs (en la rama actual,
   se mergea con el resto) usando la estructura de una spec de relay: Contexto (de qué ticket
   y PR viene), Alcance (los hallazgos), Fuera de alcance, Criterios de aceptación
   verificables, Repos afectados.
5. Escribí el archivo `followups.md` que indica el prompt:

   ```markdown
   ## Tickets de seguimiento

   - ACME-140 — Nombres consistentes en órdenes (R2-1, R2-3) · https://…/browse/ACME-140
   - ACME-141 — Tests de bordes del carrito (R2-2)
   ```

6. Si el prompt lo pide, transicioná el ticket original en el tracker.
7. `relay finish ok "<tickets creados>"`.

## Reglas

- No toques los repos de código.
- Si el tracker falla (sin acceso, MCP no configurado), no inventes claves: usá IDs locales,
  anotalo en followups.md y seguí.
