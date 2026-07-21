# agent-sandbox

> Run a coding agent in a hardened, per-project container — on plain podman or
> docker, no hypervisor required.

![Status](https://img.shields.io/badge/status-alpha-orange)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
![Shell](https://img.shields.io/badge/shell-bash-4EAA25?logo=gnubash&logoColor=white)
![Engine](https://img.shields.io/badge/engine-podman%20%7C%20docker-892CA0)

A minimal, engine-agnostic sandbox for coding agents — per-project hardening,
persistent state, host config sharing — built on ordinary podman/docker. No
hypervisor, no host modifications. It runs the same anywhere podman or docker is
installed.

> ⚠️ **Alpha.** This is early, actively-changing software. Not all entrypoints
> and flags have been manually tested yet — expect rough edges, and review the
> behavior yourself before relying on it.

## Why

- **Per-project isolation.** One sandbox per working directory, keyed off a hash
  of its path. An agent in one project can't reach another project's sandbox.
- **Hardened by default.** Non-root, `--cap-drop=ALL`, `no-new-privileges`,
  read-only rootfs, memory/cpu/pid caps. See
  [Security model](docs/security-model.md).
- **Persistent state.** `/home/agent` survives container rebuilds, so agent
  config and history stick around.
- **Portable.** One script, either engine, auto-detected.
- **Approve once.** Anything that can run host code or widen the sandbox — the
  build Containerfile, a non-loopback port — is gated behind an explicit flag.

## Requirements

- `podman` **or** `docker`
- `bash`
- `python3` 3.11+ — only when a project ships an `.agent-sandbox/config.toml`
  (needed for `tomllib`). Projects without one need nothing extra.

## Quick start

```bash
git clone https://github.com/USER/agent-sandbox && cd agent-sandbox
podman build -t agent-sandbox:latest -f Containerfile .
chmod +x agent-sandbox
mkdir -p ~/.local/bin
ln -sf "$PWD/agent-sandbox" ~/.local/bin/agent-sandbox
```

Then, in any project:

```bash
cd ~/src/some-project
agent-sandbox init        # detect toolchain + harness, scaffold .agent-sandbox/
agent-sandbox             # create (or resume) this project's sandbox, run `agent`
```

Other common launches:

```bash
agent-sandbox --new       # destroy + recreate the container (persisted home survives)
agent-sandbox -- bash     # drop into a shell instead of running the agent
agent-sandbox --build     # approve + build the project's .agent-sandbox/Containerfile
agent-sandbox name        # print this project's container name (touches no engine)
agent-sandbox exec -- ls  # run a command in the sandbox non-interactively
```

`name` and `exec` are the supervisor channel: a script outside the sandbox can
resolve the container for a directory, then drive a tool inside it (`tmux` is in
the base image) with stdout, stderr and the exit code coming straight back.

## How it works

`init` scans for marker files (`go.mod`, `package.json`, `Cargo.toml`, …),
pre-selects the matching tools, asks which agent harness to install, and
scaffolds a committed-plus-gitignored `.agent-sandbox/` directory. Sandboxes are
keyed off a hash of the working directory, so re-running from the same project
always reconnects to the same container and its persisted `/home/agent`.

The full walkthrough — scaffolding, joining a project someone else set up, and
the two things you approve once — is in
[Getting started](docs/getting-started.md).

## Documentation

| Guide | What's in it |
|---|---|
| [Getting started](docs/getting-started.md) | `init`, generated files, joining a shared project, the approval gates |
| [Configuration](docs/configuration.md) | `config.toml` / `config.local.toml`, precedence, `[env]`, env-var reference |
| [Security model](docs/security-model.md) | what's hardened and how, gVisor, the host-engine escape hatch |
| [Networking](docs/networking.md) | per-engine isolation, egress allow-listing |
| [Credentials](docs/credentials.md) | SSH agent forwarding, GitHub auth forwarding |

## Security model, in one paragraph

This gets you most of what a microVM sandbox promises — non-root, resource
limits, filesystem isolation — via ordinary container primitives, no hypervisor. It is
**not** as strong as a real microVM: a container escape is a different threat
model than a VM escape. For a stronger boundary without a hypervisor, point
`AGENT_SANDBOX_RUNTIME` at gVisor's `runsc`. The details, plus the deliberate
escape hatches (host engine socket, credential forwarding) and their tradeoffs,
are in [Security model](docs/security-model.md).

## Tests

```bash
sudo dnf install -y bats          # or: brew install bats-core
bats test/parse-config.bats test/launcher.bats test/recipes.bats test/init.bats
```

The launcher tests run against a fake engine on `PATH`, so they need neither
podman nor docker. The container smoke test is opt-in:

```bash
podman build -t agent-sandbox:latest -f Containerfile .
AGENT_SANDBOX_IT=1 bats test/integration.bats
```

## Built with AI

This project was built with the help of AI coding assistants. Review the code
and its security posture yourself before relying on it.

## License

[MIT](LICENSE) © 2026 JP Tissot
