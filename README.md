# relay

Coordina el ciclo de vida de un ticket entre tu máquina, un server remoto y agentes de código
(Claude Code, Codex), usando herdr-app/`hc`, Git, `git worktree`, `flock` y `gh`.
El diseño completo está en [docs/design.md](docs/design.md).

## Estado

| Fase | Contenido | Estado |
|---|---|---|
| F0 | Spike de herdr-app / hc | ✔ |
| F1 | `setup`, `init`, `branch`, `sync`, `status`, `install.sh` | ✔ |
| F2+ | cola remota, dispatch, preguntas, switch, review loop | pendiente |

## Instalación

Requiere bash ≥ 5 (en macOS: `brew install bash`), git ≥ 2.38 y jq. Recomendados: gh, hc.

```sh
./install.sh                 # en tu máquina (NODE=local)
./install.sh --node remote   # en el server
```

Enlaza `bin/*` en `~/.local/bin`, crea `~/.config/relay/machine.conf` (600) y el directorio de estado.

## Uso (F1)

```sh
cd ~/Documents/Workspace/acme
relay setup                  # genera acme-docs/.relay/{project,team}.conf (revisar y commitear)
relay init ACME-12 api       # rama feat/ACME-12 en docs + spec.md, y en acme-api
relay branch ACME-12 web     # suma un repo al ticket
relay status                 # repos y tickets con su estado
relay sync                   # fetch, base al día, limpieza de worktrees, ramas activas
```

## Desarrollo

```sh
make check    # shellcheck + bats (tests/)
```
