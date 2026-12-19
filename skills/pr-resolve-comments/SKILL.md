---
name: pr-resolve-comments
description: Resolver el review de un ticket de relay (archivo review-<R>.md con hallazgos [BLOCKER]/[MAJOR]/[MINOR]): corregir con commits atómicos, validar y responder cada hallazgo por ID en fix-<R>.md. Usar cuando el prompt pida esta skill o resolver un review de relay.
---

# Resolver un review (relay)

Recibís el review de una ronda. Tu trabajo es dejar el ticket listo para la próxima ronda:
corregir lo que corresponde y responder **cada** hallazgo por su ID.

## Pasos

1. Leé `spec.md` y el review completo (y los fix anteriores si los hay).
2. Para cada [MAJOR] y [MINOR], en orden:
   - Verificá que el problema existe (reproducilo si se puede).
   - Corregilo con un commit atómico en el repo que corresponde:
     `fix(<T>): <qué> (R1-2)`. Un hallazgo por commit cuando sea posible.
   - Si no corresponde corregirlo (el reviewer se equivocó, contradice la spec, está fuera de
     alcance), no lo toques y explicá por qué.
3. [BLOCKER]: solo si la spec ya lo resuelve (el humano pudo haberla actualizado). Si
   requiere una decisión de negocio, respondé `Won't fix: necesita una decisión del humano`.
   Nunca inventes esa decisión.
4. Corré la validación del nivel indicado en cada repo que tocaste.
5. Escribí el archivo de respuesta que indica el prompt (`tickets/<T>/review/fix-<R>.md`).
6. `relay finish ok "<resumen>"`: valida, commitea restos y pushea las ramas del PR.

## Formato (lo parsea relay)

```markdown
<!-- relay-fix round=1 -->
## relay fix · ronda 1

- R1-1 Fixed (a1b2c3d) — valida stock negativo y devuelve 422; test nuevo en orders.spec.ts.
- R1-2 Fixed (e4f5a6b) — el total redondeaba antes de sumar.
- R1-3 Won't fix: el nombre `qty` es el de la API externa (spec, Notas técnicas).
```

- Primera línea: `<!-- relay-fix round=<R> -->`.
- Una línea por hallazgo [MAJOR] y [MINOR] del review (los BLOCKER también, si hay):
  `- <ID> Fixed (<sha corto>) — <qué cambiaste>` o `- <ID> Won't fix: <razón concreta>`.
- `relay finish` rechaza el archivo si falta la respuesta a algún MAJOR o MINOR.

## Reglas

- No reescribas historia publicada (`push --force`), no cambies la rama base, no abras PRs.
- No hagas cambios fuera de lo que piden los hallazgos.
- Si una corrección cambia el comportamiento visible y la spec no lo define, preguntá como
  indica `relay-protocol` en vez de adivinar.
