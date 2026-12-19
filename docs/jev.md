# Jev en relay — casos de uso (análisis, no implementado)

> Estado: analizado · 2026-12-19. **Veredicto: casi todo es sobre-ingeniería** (ver la tabla
> de veredictos al final). Lo que sobrevivió, sin Jev, quedó en `design.md` como F8 (§19.5).

## Qué es Jev y qué no

Jev (TypeSafe, `api.typesafe.ai`) es un modelo de decisiones: recibe un **estado** (texto, JSON
o imágenes) y **preguntas tipadas**, y devuelve respuestas estructuradas con su probabilidad:

| Primitiva | Devuelve | Ejemplo en relay |
|---|---|---|
| `choice` | una opción (hasta ~255) con probabilidades | qué archivos importan, qué modelo usar |
| `score` | un puntaje en una rúbrica propia | dificultad, riesgo, severidad |
| `noul` | probabilidad 0–1 de que algo sea cierto | "¿el diff cumple el CA3?" |
| `box` | recuadros en una imagen | (UI, capturas) |

No escribe código ni conversa: no reemplaza a Claude ni a Codex. Sirve para las **decisiones
chicas alrededor de su trabajo**, que es justo lo que hace relay entre pasos.

Datos útiles (docs de TypeSafe, a verificar con una clave real):

- **Costo**: solo tokens de entrada, USD 0,042/M (0,021 hasta el 31/12/2026). Un diff + spec
  de ~20k tokens ≈ USD 0,001.
- **Latencia**: 0,1–0,3 s por consulta.
- **Límites**: 32k tokens por pregunta (estado incluido) y 64k por consulta; con el header
  `TypeSafe-Danger-Zone-Long-Context: true`, 262k. Muchas preguntas sobre el mismo estado
  en una consulta (fan-out).
- **Precisión**: sin benchmarks sobre código; las cifras públicas son demos o de un solo
  equipo. La propia documentación pide un set de evaluación y un camino alternativo.
- **Versiones**: fijar `jev-1.16.0`; los umbrales dependen del modelo.
- **Datos**: no entrenan con los pedidos; ruteo multi-región por defecto, `api.us.typesafe.ai`
  solo EE. UU. (1,1×).
- **Errores**: 401 clave inválida, 429/529 reintentar con backoff, 400 `max_tokens_exceeded`.

## Principios

1. **Relay llama a Jev, no los agentes.** `lib/jev.sh` (curl + jq), clave en `machine.conf`
   (600), nunca en el entorno ni en los argumentos de un agente.
2. **Opt-in por proyecto** (`project.conf`), porque se manda código a un tercero.
3. **Primero en sombra**: cada chequeo se registra en el estado y se muestra como señal
   (comentario del PR, aviso), sin cambiar decisiones. Se pasa a regla solo con evidencia.
4. **Medir antes de optimizar**: sin el costo por job (prerrequisito, abajo) no se puede
   decir si algo ahorra.
5. **La historia de relay da las etiquetas gratis**: el diff final dice qué archivos
   importaban; las rondas y los hallazgos dicen qué tan difícil era un ticket; las decisiones
   humanas en need-input dicen qué hallazgos valían. Se evalúa offline sin etiquetar a mano.

## Prerrequisito: costo y resultado por job

Registrar en `jobs/<id>/` los tokens y el costo de cada job (Claude: `usage` de la sesión
JSONL; Codex: los contadores del rollout), el modelo y el esfuerzo usados, la duración y el
resultado (rondas, hallazgos, need-input). Sirve aunque no se adopte Jev: muestra cuánto cuesta
cada ticket y cada rol (implement / review / fix / followup).

## Casos de uso

Marcados por **valor esperado** (★★★ alto) y **riesgo** si se equivoca.

### A. Calidad: verificar lo que hizo el agente

Caso documentado por TypeSafe ("verify every diff", "review finished agent runs").

| # | Chequeo | Cuándo | Forma | Valor | Riesgo |
|---|---|---|---|---|---|
| A1 | **Cobertura de la spec**: un `noul` por criterio de aceptación | antes del review | estado = spec + diff | ★★★ | bajo (orienta a Codex) |
| A2 | **Tests debilitados** (asserts borrados, tests salteados, umbrales relajados) | `relay finish` | estado = diff de tests | ★★★ | bajo si solo avisa |
| A3 | **Hallazgos válidos**: ¿el diff respalda R1-2? | antes del fix | estado = hallazgo + fragmento | ★★ | medio (filtrar uno real) |
| A4 | **Severidad**: `score` contra el MAJOR/MINOR del reviewer | después del review | | ★ | alto si decide merges |
| A5 | **Respuesta del fix**: ¿"Fixed (sha)" corrige el hallazgo? | después del fix | estado = hallazgo + diff del sha | ★★ | bajo |

Uso: A1 y A5 van al prompt del reviewer ("criterios dudosos: CA3, CA5"); A2 avisa o frena
`finish`; A3 marca los hallazgos dudosos para el fixer. A4 solo como consejo.

### B. Contexto: darle al agente lo que importa

| # | Caso | Forma | Valor | Riesgo |
|---|---|---|---|---|
| B1 | **Archivos relevantes del ticket**: ruta + resumen/símbolos de cada archivo, spec como estado | `choice` por etapas (carpetas → archivos, ≤255 opciones) | ★★ | medio (una lista mala sesga) |
| B2 | **Docs a incluir** (ADRs, prototipos, specs relacionadas) en vez de todo `EXTRA_DOCS` | `choice` / `noul` por doc | ★ | bajo |
| B3 | **Reviews anteriores relevantes** para el prompt de la ronda R (no todas) | `noul` por archivo | ★ | bajo |

B1 se puede evaluar offline ya: con los tickets cerrados de sbx y un proyecto real, comparar la lista
con los archivos que tocó el diff final (precisión y cobertura). Ojo: en iris ya corre
`codebase-memory-mcp` (índice de código), que se superpone; y Claude/Codex ya exploran bien
con grep. Solo vale si la medición muestra menos exploración (tokens) sin peor resultado.

### C. Economía: el modelo y el esfuerzo justos para cada tarea

Patrones documentados: *model router* ("estimar dificultad y riesgo") y *model cascade*
(modelo barato primero, chequear, escalar solo si falla).

| # | Caso | Cómo | Valor | Riesgo |
|---|---|---|---|---|
| C1 | **Router de modelo y esfuerzo por job**: `score` de dificultad y riesgo (spec, repos, tamaño del diff, superficie: auth, pagos, migraciones) → nivel | el worker elige `AGENT_EXTRA_ARGS` por nivel: Claude `--model` (sonnet/opus); Codex `-m` y `-c model_reasoning_effort=low\|medium\|high` | ★★★ | medio |
| C2 | **Cascada**: implement/fix con el nivel barato; si A1/A2 o la validación fallan, el siguiente fix escala de nivel | nivel guardado en `reviews/<T>.json` | ★★★ | bajo (el review sigue) |
| C3 | **Review proporcional al riesgo**: ticket trivial (docs, typo) → reviewer barato o 1 ronda; superficie riesgosa → reviewer fuerte, `MAX_REVIEW_ROUNDS` +1, `VALIDATION_LEVEL=full` | `score` de riesgo del diff | ★★ | medio |
| C4 | **Rol por agente**: qué agente conviene para este ticket (p. ej. Codex para revisar, Claude para UI) | `choice` | ★ | bajo |
| C5 | **Validación proporcional**: `minimal / standard / full` según lo que tocó el diff | `choice` | ★★ | medio (saltear e2e necesarios) |

Etiquetas para calibrar C1/C3 sin trabajo manual: rondas que necesitó cada ticket, hallazgos
MAJOR, need-input, fallos. Un ticket que cerró en una ronda con el modelo barato era "fácil".

La tabla de niveles vive en `project.conf` (p. ej. `TIER_low_claude="--model sonnet"`,
`TIER_high_codex="-c model_reasoning_effort=high"`); Jev solo elige el nivel. Sin Jev,
el nivel default es el de hoy.

### D. Operación: menos intervención humana y menos tokens quemados

| # | Caso | Forma | Valor | Riesgo |
|---|---|---|---|---|
| D1 | **Estado de la pantalla del agente** (`hc read`): ¿espera input, pregunta, diálogo de permisos, error en bucle, trabado? | `choice` sobre el texto de la pantalla | ★★★ | bajo |
| D2 | **Agente dando vueltas**: misma acción/error repetido N veces → interrumpir y need-input | `noul` sobre los últimos turnos | ★★ | medio |
| D3 | **Triage de un job fallido**: red, auth, permisos, test, timeout → reintento automático si es transitorio | `choice` sobre el log | ★★ | bajo |
| D4 | **Pregunta que ya responde la spec**: si la spec/handover/answer anterior la contesta con alta probabilidad, responder citando la sección; si no, al humano | `noul` + cita (patrón *citation check*) | ★★ | alto (en sombra mucho tiempo) |

D1 ataca un problema real: hoy relay detecta diálogos con heurísticas que se rompen cuando
Claude cambia la interfaz (el diálogo de `AskUserQuestion` ya cambió una vez; el
`blocked (permission)` de iris quedó sin explicar).

### E. Tool-calling: lenguaje natural sin perder seguridad

| # | Caso | Forma | Valor | Riesgo |
|---|---|---|---|---|
| E1 | **Telegram en lenguaje natural**: "mergeá el de descuentos" → `choice` entre los comandos permitidos + argumentos entre los tickets que existen; relay valida con las mismas regex y pide confirmación con botón | patrón *function calling* | ★★ | bajo con confirmación |
| E2 | **Reply libre a un aviso**: "dale otra vuelta" sobre un need-input → `continue` | `choice` entre las 3 acciones + "ninguna" | ★ | bajo con confirmación |

Se mantiene la regla de §14: nunca texto libre a una shell. Jev solo elige dentro de la
allowlist y relay confirma antes de actuar.

### F. Aparte: la skill de TypeSafe para los agentes

`typesafe-ai/skills` (MIT) enseña a Claude/Codex a escribir código que use Jev. Útil solo en
proyectos que construyan producto con Jev; se instalaría con `install.sh --agents --with
typesafe` (vendorizada en un commit fijo, enlazada como las skills de relay, revertible con
`--uninstall`). Independiente de A–E.

## Orden sugerido si se adopta

1. Costo por job (sin Jev) y `lib/jev.sh` + `install.sh --jev` (valida la clave con
   `GET /v1/models`).
2. En sombra: A1, A2, D1 (alto valor, bajo riesgo).
3. Evaluaciones offline con la historia: B1 (archivos) y C1 (dificultad).
4. C1 + C2 (router y cascada) con niveles en `project.conf`: es donde está el ahorro.
5. Pasar a regla lo que la medición respalde; E1 cuando el resto esté estable.

## Preguntas abiertas

- Clave de prueba para medir latencia desde iris y calidad sobre código real.
- ¿Un proyecto de cliente puede mandar código a TypeSafe? ¿Hace falta el endpoint de EE. UU.?
- Flags reales de esfuerzo de Claude Code (modelo sí: `--model`); Codex: `model_reasoning_effort`.
- ¿Se cobra el estado una vez por consulta o por pregunta? (cambia el costo del fan-out)

## Veredictos (2026-12-19)

Criterio: ¿agrega algo que Claude y Codex no hagan ya bien, aunque más lento? relay toma
5–10 decisiones por ticket y en cada una ya corre un agente; las ventajas de Jev (100× más
barato, 150 ms) pesan con miles de decisiones, no con diez. El ahorro real está en elegir
un modelo más barato cuando alcanza, y eso se resuelve con reglas.

| Caso | Veredicto | Por qué |
|---|---|---|
| Costo por job | **Sí** (sin Jev) | Sin medir no se optimiza nada → F8 |
| A1 Cobertura de la spec | No | Codex ya revisa criterio por criterio y encontró fallas reales |
| A2 Tests debilitados | No | Una línea en adversarial-review y, si hace falta, una heurística sobre el diff |
| A3 Hallazgos válidos | No | El fixer ya verifica y puede responder "Won't fix" |
| A4 Severidad | No | Otro modelo opinando, con merges en juego |
| A5 Respuesta del fix | No | La ronda siguiente ya lo verifica |
| B1 Archivos relevantes | No | Los agentes exploran bien con grep; ver aparte el índice de código |
| B2/B3 Docs y reviews a incluir | No | Pocos archivos; el agente descarta solo |
| C1 Router de modelo/esfuerzo | **Tal vez**: mecanismo sí, Jev no | Los niveles valen; el nivel lo elige quien escribe la spec → F8 |
| C2 Cascada | **Sí** (sin Jev) | Regla: MAJOR o fix fallido → sube un nivel → F8 |
| C3 Review según riesgo | No con Jev | Patrones de rutas en project.conf, si algún día hace falta |
| C4 Agente por ticket | No | Defaults por rol |
| C5 Validación proporcional | No | Igual que C3 |
| D1 Pantalla del agente | No | hc ya da el estado; lo que se rompió fue contestar el diálogo, no detectarlo |
| D2 Agente dando vueltas | No | No pasó; si pasa, tope de tiempo o turnos |
| D3 Triage de fallos | No | Pocos fallos; una persona los mira en segundos |
| D4 Responder desde la spec | No | Si la spec responde, el agente no debería preguntar |
| E1/E2 Telegram en lenguaje natural | No | Botones y comandos alcanzan |
| F Skill de TypeSafe | **Sí, condicionado** | Solo para proyectos que construyan con Jev → F8 opcional |
