# Índice de código para los agentes (codebase-memory-mcp) — análisis

> Estado: analizado · 2026-12-19. **Veredicto: tal vez, con experimento medido** (F8, §19.5
> de `design.md`). relay no depende de esto: es una integración opcional.

## Qué es

[DeusData/codebase-memory-mcp](https://github.com/DeusData/codebase-memory-mcp) (MIT, v0.13.0
del 2026-12-09, ~50k estrellas): servidor MCP en C, con modo CLI y un daemon por cuenta.

- **Índice local**: grafo de símbolos, llamadas, rutas, infraestructura y docs con
  tree-sitter (165 gramáticas), resolución de tipos propia (sin language servers), BM25 y
  búsqueda semántica con un modelo de embeddings incluido en el binario.
- **Sin red ni LLM** para indexar o consultar; sin telemetría (según el README). Lo que las
  herramientas devuelven entra al contexto del agente y llega a su proveedor, como cualquier
  archivo que lea.
- **Almacenamiento**: SQLite por proyecto en `~/.cache/codebase-memory-mcp/` (`CBM_CACHE_DIR`).
- **Herramientas útiles para relay**: `search_graph`, `trace_path` (quién llama a qué),
  `get_code_snippet`, `get_file_outline`, `get_architecture`, `detect_changes` (diff →
  símbolos afectados, riesgo y tests impactados con `scope: "tests"`), `index_repository`,
  `delete_project`, `check_index_coverage`.
- **CLI de un disparo**: `codebase-memory-mcp cli index_repository --repo-path <dir>`,
  `codebase-memory-mcp cli --json <herramienta> …`.

## Por qué podría valer

1. **Menos exploración**: el README cita un preprint (arXiv 2603.27277, 31 repos) con 10× menos
   tokens y 2,1× menos llamadas a herramientas que leer archivo por archivo. Sin verificar:
   todos los números son de los autores; no hay comparación independiente contra grep.
2. **`detect_changes` en el review**: el prompt de Codex arranca con los símbolos y tests que
   toca el diff. Determinístico y gratis. Probablemente lo más valioso.
3. **Medible con lo que ya hace relay**: su guía (`docs/MEASURING_SAVINGS.md`) pide SHAs
   fijos, worktrees limpios y sesiones pareadas, que es como trabaja relay. Con el costo por
   job de F8 la comparación sale casi sola.

## Problemas para relay

| Tema | Detalle | Cómo lo resolvería |
|---|---|---|
| Worktrees | El índice se identifica por ruta absoluta; cada worktree es un índice aparte (`index_worktree=true`) o se ignora (`ignore_worktrees`). El clon principal en iris puede estar en otra rama (los de un proyecto real, en ramas de otro agente) | Indexar `.worktrees/<T>/<repo>` al arrancar el job (async) y `delete_project` en `loop_cleanup`/limpieza. Costo: segundos por repo chico |
| Instalador invasivo | `install` agrega en Claude MCP + skill + 3 subagentes + hooks (PreToolUse en Grep/Glob/Bash, PostToolUse en Read); en Codex MCP + `AGENTS.md` + skill + hooks que hay que aprobar a mano con `/hooks` (imposible sin pantalla) | relay registra solo el MCP y la skill (`--skip-config` y su propia configuración, o `--no-hooks`), con backup y manifiesto para `--uninstall`. Sin hooks el agente puede ignorar el índice: medirlo |
| Versión compartida | Todos los procesos de la cuenta tienen que usar el mismo binario y caché. En iris otro agente ya usa la 0.10.2 | Detectar el binario instalado y reusarlo; si hay que actualizar, acordarlo con quien más lo use. Fijar versión |
| Madurez | RCs dos veces por semana; cada versión desde 0.10 obliga a reindexar todo; la 0.13 cambió nombres calificados; 480 issues abiertos, 5 alertas de seguridad | Versión fija, reindexación barata (índices por job, efímeros) |
| Recursos | Binario ~290 MB; presupuesto de RAM por fracción de la total (3,8 GB de 15 en iris) | `CBM_MEM_BUDGET_MB`; límites `index_max_*` para monorepos |

## Experimento propuesto (F8, después del costo por job)

1. Integración opcional: `install.sh --agents --with codebase-memory` (detecta o instala el
   binario en versión fija, registra el MCP y la skill en Claude y Codex) y
   `CODE_INDEX=cbm` en `project.conf`.
2. Ciclo de vida en el worker: indexar el worktree al crear el directorio del ticket;
   borrar el índice en la limpieza.
3. `detect_changes` (con `scope: "tests"`) en el prompt del reviewer.
4. Medición: tickets pareados (mismo ticket, mismo SHA, con y sin índice) en sbx y 2–3 de
   un proyecto real. Métricas: tokens y costo por rol, duración, rondas de review, hallazgos.
5. Se queda si baja el costo sin empeorar los reviews; si no, se quita con `--uninstall`.
