# Security model

## What's hardened, and how

| Control | How |
|---|---|
| Non-root | image runs as uid 1000 (`agent`), never root |
| No privilege escalation | `--security-opt no-new-privileges` |
| Minimal capabilities | `--cap-drop=ALL` |
| Read-only rootfs | `--read-only` + tmpfs for `/tmp` only |
| Resource limits | `--memory`, `--cpus`, `--pids-limit` (env-overridable) |
| Network | see [Networking](networking.md) — isolation differs by engine |
| Engine portability | `AGENT_SANDBOX_ENGINE=podman\|docker`, auto-detected otherwise |

This gets you most of what a microVM sandbox promises (non-root, resource
limits, filesystem isolation) via ordinary container primitives — no hypervisor
required. It is **not** as strong a boundary as a real microVM: a container
escape is a different threat model than a VM escape. If you need that stronger
boundary without a hypervisor, point `AGENT_SANDBOX_RUNTIME` at gVisor's `runsc`
(works under both podman and docker as a drop-in OCI runtime):

```bash
AGENT_SANDBOX_RUNTIME=/usr/local/bin/runsc agent-sandbox
```

## Escape hatch: the host's container engine

Some projects' tests bring up service containers — testcontainers, a local
database or service stack. The sandbox has no engine of its own, and the
controls above are exactly the ones a nested engine would need relaxed. For
those sessions:

```bash
AGENT_SANDBOX_ENGINE_SOCKET=1 AGENT_SANDBOX_NETWORK=host agent-sandbox
```

This mounts the socket and sets `DOCKER_HOST`; it does **not** install a client.
Tools like testcontainers speak the API over HTTP and need none, but `docker ps`
at a prompt is `command not found` until the project picks up the `docker-cli`
tool in `agent-sandbox init` (auto-detected from a compose file).

**This ends the sandbox for that launch.** The socket is the host engine's full
API: anything that reaches it can start a container on the *host* mounting any
path you can read. Every control in the table above is bypassed rather than
weakened, because what it spawns is a sibling on the host, not a child of the
sandbox. Rootless podman bounds the damage at "everything you can touch" — your
keys, your repos, your `gh` token.

Concretely: `docker ps` inside such a sandbox lists every container on your host,
including the sandbox's own. It can stop them, or start new ones mounting `/`.

It is an environment variable and not a config key on purpose. Typing it is the
approval, and the approval expires with the command. A sandbox created with the
socket cannot be resumed by a launch that did not ask for one — the launcher
errors and tells you to `--new` — so a socket session is never inherited by
accident.

Both variables are needed, and they stay separate because each does one thing.
`AGENT_SANDBOX_ENGINE_SOCKET` lets you *start* the containers; without
`AGENT_SANDBOX_NETWORK=host` you cannot *reach* them, because pasta gives the
sandbox no route to the host's loopback, which is where testcontainers publishes
them. A variable that silently switched off your network isolation would make
the command stop describing what it does.

Rootless podman's socket is not listening by default:

```bash
systemctl --user enable --now podman.socket
```

On an SELinux host the sandbox also gets
`--security-opt label=type:container_runtime_t`, the type permitted to talk to
the engine socket. Confinement stays on; the socket itself is never relabelled,
because it is live and shared with the host's own podman. This is applied for
podman only — docker plus SELinux is untested.
