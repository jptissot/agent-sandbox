# AGENTS.md

This file provides guidance to coding agents when working with code in this repository.

## What this is

`agent-sandbox` runs a coding agent (claude-code, omp, pi, opencode) inside a
hardened, per-project podman/docker container — non-root, `--cap-drop=ALL`,
`no-new-privileges`, read-only rootfs, isolated network. No hypervisor. The user
docs live in `README.md` and `docs/`; this file is the internal map.

## Commands

```bash
# Build the base image (fedora:44 + universal tools). The launcher also builds
# this on demand as agent-sandbox-base:latest; the tag below is the default
# IMAGE for projects with no .agent-sandbox/config.toml.
podman build -t agent-sandbox:latest -f Containerfile .

# Run the fast test suites (fake engine on PATH — no podman/docker needed).
bats test/parse-config.bats test/launcher.bats test/recipes.bats test/init.bats

# One test, or a subset, by name regex.
bats test/launcher.bats --filter "engine socket"

# Container smoke test (opt-in; needs a built image).
AGENT_SANDBOX_IT=1 bats test/integration.bats

# Validate every recipe TOML.
python3 lib/recipes.py --validate
```

There is no CI, linter, or build step. `python3` 3.11+ (for `tomllib`) is only
needed when a project ships an `.agent-sandbox/config.toml`.

## Architecture

Three cooperating pieces, split so that config/recipe parsing is testable
without a container engine:

- **`agent-sandbox`** (bash, ~850 lines) — the launcher. The *only* thing that
  touches the engine. Resolves per-project identity, loads config, enforces the
  approval gates, then `run`/`start` + `exec`. Read this first.
- **`lib/parse-config.py`** — reads `config.toml` + `config.local.toml`, emits
  NUL-delimited `key=value` records the launcher slurps into `CFG_*` vars.
  **Parsed, never sourced** — a config file can never run host code.
- **`lib/init.py`** + **`lib/recipes.py`** — the `init` subcommand. A compiler:
  recipes in (`lib/recipes/{harness,tool}/*.toml`), generated `.agent-sandbox/`
  files out. `init.py` never invokes the engine; it writes files and exits, then
  the launcher builds. Nothing reads a recipe after `init` — by launch time the
  chosen harness is just a string in `config.toml`'s `cmd`.

### Per-project identity

Everything is keyed off `sha256(pwd)[:12]`: the container name
(`agentbox-<basename>-<hash>`), the per-project image tag, and the state dir
(`.agent-sandbox/state/`, gitignored). Re-running from the same directory always
reconnects to the same container and its persisted `/home/agent` (which survives
rebuilds — this is where agent config/history live).

### The two approval gates

Both defend the same thing: `.agent-sandbox/` is meant to be committed, so it can
arrive from an untrusted `git clone`.

1. **Containerfile build** — `.agent-sandbox/Containerfile` runs shell at build
   time, *outside* the runtime sandbox. Never built until approved. Approval is
   content-addressed: the fingerprint in `state/image.hash`, so first-use and
   drift are one mechanism. Approve with `--build`.
2. **Config keys that widen the sandbox** — a non-loopback `network.mode` or a
   port published beyond loopback (see `config_gate_reason`). Fingerprint in
   `state/config.hash`. Approve with `--new` (which recreates the container).

A project can trip both; `pending_approval_flags` always names *every* still-
outstanding flag so the user isn't bounced between them.

### Config precedence and locality

`env var > config.toml > built-in default`. `config.toml` is committed;
`config.local.toml` is gitignored. `LOCAL_ONLY` keys (`env_file`, `config`,
`ssh`) are refused in the committed file — they name host paths or forward
credentials, per-developer choices that must not travel on clone.

### Mounts are fixed at create time

A running container's mounts/image can't change on resume. So the launcher
**warns or errors rather than silently recreating** on drift (config change,
engine-socket or ssh-forward mismatch) — destroying a live agent session because
a file changed in another shell is the worse failure. `--new` is the explicit
"yes, recreate."

### Recipes

Two kinds under `lib/recipes/`: `harness` (an agent CLI; **requires `cmd`**) and
`tool` (a runtime; **requires `detect`** marker files for auto-selection).
`init` detects markers, pre-selects tools, asks which harness, and emits their
`install` lines into the generated Containerfile. `env` bakes into the image;
`runtime_env` is passed at `run` time (e.g. redirecting a cache off the
read-only root — see `bun.toml`).

## Conventions specific to this codebase

- **The comments are the spec.** This code is deliberately, heavily commented
  with the *why* behind non-obvious choices (SELinux label behavior, engine
  differences, socket relabeling). When changing a line, read its comment first
  and update it — don't strip it.
- **`|| rc=$?`, never `if ! python3 ...`.** Inside `if !`, `$?` is the *negated*
  status, so a meaningful non-zero exit (e.g. init's exit 3 "local mode, do not
  build") reads as success. This pattern appears at every python3 call and is
  load-bearing.
- **init.py exit codes** are a contract: `0` success/build, `1` refused, `2`
  invalid recipe, `3` local mode (caller must NOT build). The launcher branches
  on these.
- **`:z` vs `:Z` on mounts.** `:Z` stamps a private per-container SELinux
  category; use it only for mounts unique to one sandbox (`/workspace`,
  `/home/agent`). Shared host files (gh config, ssh/engine sockets) use `:z` or
  no relabel — `:Z` would relabel them out from under other running sandboxes.
- **podman vs docker** diverge in two places: UID mapping
  (`--userns=keep-id:uid=1000` vs `--user $(id -u):$(id -g)`) and network
  isolation (pasta/slirp4netns vs a per-project bridge). Keep both paths working.
- The launcher tests run against `test/helpers/fake-engine` on `PATH`; when you
  add an engine call to the launcher, teach the fake engine to answer it or the
  tests break.

## Maintaining this file

Keep this file for knowledge useful to almost every future agent session in this project.
Do not repeat what the codebase already shows; point to the authoritative file or command instead.
Prefer rewriting or pruning existing entries over appending new ones.
When updating this file, preserve this bar for all agents and keep entries concise.
