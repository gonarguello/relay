# relay

Coordina el ciclo de vida de un ticket entre tu máquina, un server remoto y agentes de código
(Claude Code, Codex): spec, implementación en el server, preguntas al humano (ventana,
terminal o Telegram), cambio de máquina sin perder trabajo, PRs, review por agentes o por una
persona, merge y tickets de seguimiento. Usa herdr-app/`hc`, Git, `git worktree`, `flock` y `gh`.

- **Uso:** [docs/usage.md](docs/usage.md)
- **Diseño y decisiones:** [docs/design.md](docs/design.md)

## Estado

| Fase | Contenido | Estado |
|---|---|---|
| F0–F1 | spike de herdr; `setup`, `init`, `branch`, `sync`, `status`, `install.sh` | ✔ |
| F2–F3 | cola remota, `dispatch`, `finish`, preguntas, `reply`, park/resume, bot de Telegram | ✔ |
| F4 | `switch-remote`, `switch-local`, `resume`, handover y WIP | ✔ |
| F5–F6 | `relay pr`, review loop por agentes y por una persona, merge, seguimiento | ✔ |
| F7 | `relay doctor`, `relay gc`, recuperación de jobs colgados, `/dispatch` y `/sync` en el bot, instalación en una línea y `relay update`, guía de uso | ✔ |
| F9 | flujo interactivo: la skill `relay` arma tickets y specs desde la conversación con tu agente | en curso |
| F8 | economía: costo por job, niveles de modelo y esfuerzo (propuesta) | pendiente |

## Instalación rápida

Requiere bash ≥ 5 (en macOS: `brew install bash`), git ≥ 2.38, jq y hc; en el server además
gh, flock, curl y systemd.

```sh
curl -fsSL https://raw.githubusercontent.com/gonarguello/relay/main/get.sh | bash
```

En cada máquina (primero el server, después tu computadora). Un asistente pregunta lo
necesario: rol, carpeta de proyectos, server, agentes, Telegram. Después, en cada proyecto:
`relay setup`, otro asistente (repos, validación, review, tracker, grupo de Telegram).

El código queda en `~/.local/share/relay`; `relay update` (y `relay update --remote`) lo
actualiza. Para desarrollar, cloná el repo y corré `./install.sh` desde ahí.

## Uso

Abrí Claude o Codex en el workspace y contale en qué querés trabajar ("quiero exportar las
órdenes a Excel", "vamos con ACME-12"). Con la skill `relay`, el agente arma con vos el ticket
y la spec, y lo implementa ahí mismo o en el server; abre el PR cuando le das el OK.

Por debajo, un comando por paso:

```sh
relay init ACME-12 --spec spec.md   # rama + spec en docs
relay dispatch ACME-12        # lo implementa un agente en el server (lo ves en herdr-app)
relay reply ACME-12 "USD"     # si el agente preguntó algo
relay pr ACME-12              # PRs + review + merge
```

## Desarrollo

```sh
make check    # shellcheck + bats (tests/)
```
