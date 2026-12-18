---
name: relay-handover
description: Escribir handover.md para pasar un ticket de relay a otra máquina u otro agente (switch-remote / switch-local), con `relay pack-context`. Usar cuando el prompt pida esta skill o un handover de relay.
---

# Handover de relay

Otro agente, en otra máquina y **sin tu historial**, va a continuar este ticket leyendo solo
lo que esté en git: spec.md, el código (incluido lo no commiteado, que relay traslada) y el
handover.md que escribas ahora. Escribí para esa persona.

## Pasos

1. Desde el directorio del ticket (o la raíz del workspace en local), ejecutá:

   ```sh
   relay pack-context
   ```

   Imprime el estado objetivo de cada repo (status, commits, diff contra la base), las
   preguntas abiertas y la nota del humano; deja creado `tickets/<T>/handover.md` con las
   secciones y el frontmatter. No inventes nada que contradiga esa salida.

2. Escribí `tickets/<T>/handover.md` reemplazando los comentarios de cada sección.
   No toques el frontmatter (lo maneja relay).

   - **Nota del humano**: copiala tal cual.
   - **Trabajo completado**: qué está hecho, por repo. Mencioná los commits clave.
   - **Decisiones técnicas**: cada decisión con su porqué. Solo lo que no se deduce del
     código ni de la spec.
   - **Estado WIP**: lo que quedó a medio hacer. Para cada archivo sin commitear: qué
     cambio es y si compila / pasa tests.
   - **Problemas abiertos**: tests rotos, bugs vistos, dudas técnicas, preguntas de negocio
     pendientes (con el contexto para responderlas).
   - **Immediate Next Steps**: pasos concretos, ordenados, verificables. El primero tiene
     que poder empezarse sin releer todo. Obligatoria.

   Máximo ~150 líneas. Nada de relleno ni de resumen de la spec.

3. Ejecutá:

   ```sh
   relay pack-context --done
   ```

   Verifica que el handover esté completo y avisa a relay. Si falla, corregí y repetí.

4. Terminá tu turno. **No** commitees, no pushees, no sigas con la tarea y no llames a
   `relay finish`: relay guarda los docs y el trabajo en curso y cierra esta sesión.
