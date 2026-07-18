# Configuration

Drop an `.agent-sandbox/config.toml` in a project to give that project its own
sandbox settings:

```toml
image = "agent-sandbox:latest"
cmd   = ["omp"]                      # what bare `agent-sandbox` runs here
env_file = ".agent-sandbox/env"      # passed to the engine's --env-file

[network]
mode  = "none"                       # pasta|slirp4netns|none|host|<bridge-name>
ports = ["127.0.0.1:3000:3000"]

[resources]
memory = "8g"
cpus   = 4
pids   = 1024

[env]                                    # committed, travels on clone
GOPRIVATE          = "github.com/acme/*" # private modules skip the proxy
GIT_CONFIG_COUNT   = "1"                 # rewrite https -> ssh for the fetch
GIT_CONFIG_KEY_0   = "url.git@github.com:.insteadOf"
GIT_CONFIG_VALUE_0 = "https://github.com/"

[[config]]
from = "~/.omp/agent/models.yml"
to   = ".omp/agent/models.yml"
mode = "mount"

[[config]]
from = "~/.pi/agent/settings.json"
to   = ".pi/agent/settings.json"
mode = "seed"
```

The file is parsed, never sourced, so it cannot execute host code. It needs
python3 3.11+ on the host for `tomllib` — only when the file exists. Projects
without one need nothing new and behave exactly as before.

## Host paths are local-only, and the parser enforces it

Exactly two keys name a host path — `env_file` and `[[config]].from` — and a
committed host path doesn't degrade for a developer who lacks it, it stops them
launching entirely. Put them in `config.local.toml`; `config.toml` rejects them.

## Precedence

`AGENT_SANDBOX_*` > `config.local.toml` > `config.toml` > built-in default.
Tables merge key by key, so a local `[resources] memory` override leaves the
shared `cpus` alone; lists replace wholesale.

## The `[env]` table

`[env]` merges key-by-key like `[resources]`, is safe to commit (it can't widen
the sandbox), and refuses `HOME`/`PATH` in its values (`PATH` belongs to a
recipe's `runtime_env`).

For the end-to-end private-Go-module setup, pair `[env]` (`GOPRIVATE` + the
`GIT_CONFIG_*` https→ssh rewrite above) with
[SSH agent forwarding](credentials.md#ssh-agent-forwarding) so `go build`
fetches over the forwarded agent.

## Environment variables

| Variable | Default | Purpose |
|---|---|---|
| `AGENT_SANDBOX_ENGINE` | auto-detect | `podman` or `docker` |
| `AGENT_SANDBOX_IMAGE` | `agent-sandbox:latest` | image to run |
| `AGENT_SANDBOX_CMD` | `agent` | command run by default |
| `AGENT_SANDBOX_MEMORY` | `4g` | memory cap |
| `AGENT_SANDBOX_CPUS` | `2` | cpu cap |
| `AGENT_SANDBOX_PIDS` | `512` | pid cap |
| `AGENT_SANDBOX_NETWORK` | engine-specific | network mode / name |
| `AGENT_SANDBOX_RUNTIME` | engine default | alternate OCI runtime (e.g. `runsc`) |
| `AGENT_SANDBOX_FORWARD_GH` | `1` | mount host `gh` auth |
| `AGENT_SANDBOX_FORWARD_SSH` | `0` | forward host ssh-agent (opt-in; overrides `[ssh] forward`) |

Every variable above overrides the matching `.agent-sandbox/config.toml` setting
for a single run. `AGENT_SANDBOX_LIB` (default: `lib/` beside the script)
relocates `parse-config.py`.

Two more variables gate the host-engine escape hatch —
`AGENT_SANDBOX_ENGINE_SOCKET` and `AGENT_SANDBOX_NETWORK=host` — and are
documented in [Security model](security-model.md#escape-hatch-the-hosts-container-engine).
