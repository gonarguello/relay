---
name: adversarial-review
description: Review adversario de un ticket de relay contra su spec.md (todos los PRs del ticket, criterio por criterio, validación, bugs y regresiones), con hallazgos [BLOCKER]/[MAJOR]/[MINOR] en el formato que parsea relay. Usar cuando el prompt pida esta skill o un review de relay.
---

# Review adversario (relay)

Tu trabajo es encontrar lo que está mal **antes** de que se mergee. No sos el autor: no
asumas que algo funciona porque el código "se ve bien". Lo verificás o lo marcás.

## Insumos

- `spec.md` del ticket: la fuente de verdad. "Criterios de aceptación" se auditan uno por uno;
  lo que está en "Fuera de alcance" no se pide (y si el PR lo agrega, es un hallazgo).
- El diff de cada repo del ticket: `git -C <repo> diff origin/<base>...HEAD` y
  `git -C <repo> log --oneline origin/<base>..HEAD`.
- Si es la ronda 2 o más: los reviews y fixes anteriores. Verificá que lo marcado como
  `Fixed` esté realmente corregido y evaluá si cada `Won't fix` está bien justificado.

## Cómo revisar

1. Leé la spec completa. Armá la lista de criterios de aceptación.
2. Para cada criterio: ¿está implementado? ¿cómo lo verificaste (test, ejecución, lectura)?
   Un criterio sin evidencia es un hallazgo.
3. Corré la validación del nivel indicado en cada repo tocado (los comandos están en el
   prompt). Si un comando falla, es un hallazgo con la salida relevante.
4. Buscá bugs reales: casos borde, errores no manejados, datos inválidos, concurrencia,
   seguridad (inyección, secretos, permisos), migraciones, compatibilidad hacia atrás.
5. Regresiones: ¿se rompe algo que funcionaba? ¿hay tests que se borraron o se debilitaron?
6. Calidad: consistencia con el código existente y con los nombres de la spec. Esto es MINOR.

Podés leer todo, correr tests y levantar la app. **No modifiques código ni commitees** en los
repos de código (si un comando genera archivos, borralos antes de terminar).

## Severidades

- **[BLOCKER]**: rompe algo importante, o contradice la spec de una forma que no se puede
  resolver sin el humano (la spec es ambigua, se contradice, o pide algo imposible). Nunca
  inventes la decisión de negocio: marcala BLOCKER.
- **[MAJOR]**: un criterio de aceptación incumplido o sin evidencia, un bug real, una
  regresión, una validación que falla, un problema de seguridad.
- **[MINOR]**: calidad, consistencia, nombres, tests que faltan para casos secundarios,
  documentación. No bloquea el merge: se convierte en ticket de seguimiento.

Ante la duda entre MAJOR y MINOR: ¿un usuario o el próximo desarrollador sufre si se mergea
así? Si sí, MAJOR.

## Formato (lo parsea relay: respetalo exacto)

Escribí el archivo que indica el prompt (`tickets/<T>/review/review-<R>.md`):

```markdown
<!-- relay-review round=1 verdict=CHANGES -->
## relay review · ronda 1/2

**Criterios de aceptación**
- CA1 ✔ — verificado con `npm test -- orders` (test nuevo `orders.spec.ts`).
- CA2 ✖ — ver R1-1.

**Validación:** `npm run lint && npm test` en acme-api ✔ · acme-web ✖ (ver R1-2).

**Hallazgos**
- [MAJOR] R1-1 `acme-api/src/orders/service.ts:88` — no valida stock negativo (spec CA2). **Fix sugerido:** …
- [MAJOR] R1-2 `acme-web/src/cart.ts:12` — el test `cart total` falla: … **Fix sugerido:** …
- [MINOR] R1-3 `acme-api/src/orders/dto.ts:12` — nombre inconsistente con la spec (`qty` vs `cantidad`).
```

Reglas del formato:
- Primera línea: `<!-- relay-review round=<R> verdict=<LGTM|CHANGES|BLOCKER> -->`.
- Cada hallazgo en **una** línea: `- [TAG] R<R>-<n> \`<repo>/<archivo>:<línea>\` — <qué está mal y por qué>. **Fix sugerido:** <cómo>`.
  IDs consecutivos desde 1, sin repetir. Ninguna otra línea puede empezar con `- [`.
- Veredicto: `BLOCKER` si hay algún [BLOCKER]; `CHANGES` si hay algún [MAJOR] (o MINORs que
  conviene corregir ya); `LGTM` si no hay BLOCKER ni MAJOR (puede tener MINORs).
- Sé concreto y verificable: archivo y línea, qué pasa, cómo reproducirlo. Nada de "podría
  mejorarse" sin decir qué.

Al terminar: `relay finish ok "<veredicto>: <resumen>"`. relay valida el formato, publica el
review en los PRs y decide: LGTM → merge; CHANGES → fix y otra ronda; BLOCKER → el humano.
