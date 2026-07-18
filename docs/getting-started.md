# Getting started

## Install

```bash
git clone https://github.com/USER/agent-sandbox && cd agent-sandbox
podman build -t agent-sandbox:latest -f Containerfile .
chmod +x agent-sandbox
mkdir -p ~/.local/bin
ln -sf "$PWD/agent-sandbox" ~/.local/bin/agent-sandbox
```

(Swap `podman build` for `docker build` if docker is your engine.)

## Setting up a project

```bash
cd ~/src/some-project
agent-sandbox init
```

`init` scans the project for marker files (`go.mod`, `package.json`,
`Cargo.toml`, …), pre-selects the matching tools, asks which agent harness to
install, and generates:

```
.agent-sandbox/
    Containerfile        # local — the project's toolchain (shareable)
    config.toml          # local — image, cmd, [network], [resources], [init] (shareable)
    config.local.toml    # local — [[config]], env_file, your overrides
    env                  # local — secrets
    .gitignore           # local — ignores the whole dir; uncomment to share
    state/               # local — persisted /home/agent, per-machine
```

`init` writes a `.gitignore` that ignores the whole directory by default, so
nothing here reaches git until you ask. To share the project's toolchain and
launch settings with the repo, uncomment the `.gitignore` line and the
`Containerfile`/`config.toml` entries in it — `config.local.toml`, `env` and
`state/` stay ignored. See [Configuration](configuration.md) for what goes in
each file.

On a terminal, `init` shows an arrow-key picker — `↑`/`↓` to move, `space` to
toggle, `a`/`n` for all/none, `enter` to accept, `q` to abort. When input is
piped (a script, CI, or `ssh … </dev/null`) it falls back to a numbered prompt,
so both work everywhere.

To skip the prompts entirely, name the selection on the command line:

```bash
agent-sandbox init --tools go,node --harness pi --default pi
```

Each flag stands in for its prompt; omit one and `init` still asks for that part.
`--default` must be one of the `--harness` names. Run `agent-sandbox init --help`
for the full list.

## Joining a project someone else set up

```bash
git clone git@github.com:acme/myapp && cd myapp
agent-sandbox init      # reads [init], writes your config.local.toml
agent-sandbox --build   # after reading the Containerfile
```

`init` sees the shared `config.toml`, reads `[init]` to learn which harnesses the
project uses, checks your host for each one's config, and writes only
`config.local.toml`. It does not build.

## Two things need approving once

The directory can arrive from a `git clone`, so two things are gated:

- **`.agent-sandbox/Containerfile`** runs shell at *build* time — outside the
  sandbox's protections, before `--cap-drop` and the isolated network are what
  contains it. It is never built until you approve it with `--build`, which
  records its hash. Change it, or `git pull` a change, and it re-asks.
- **Config keys that widen the sandbox** — `[network] mode` outside
  `pasta`/`slirp4netns`/`none`, or a `ports` entry that isn't loopback — refuse
  until `agent-sandbox --new`.

Everything else launches without ceremony: `image`, `cmd` and `[resources]`
can't widen anything, and an `AGENT_SANDBOX_*` env var is you asking out loud.

## Usage

```bash
cd ~/src/some-project
agent-sandbox              # creates (or resumes) this project's sandbox, runs `agent`
agent-sandbox --new        # destroy + recreate the container (persisted home survives)
agent-sandbox --build      # rebuild the project image, then run
agent-sandbox --bash       # drop into a shell instead of running the agent
agent-sandbox -- <cmd>     # run an arbitrary command instead of the agent
agent-sandbox --help       # full usage: flags, subcommands, env vars
```

Sandboxes are keyed off a hash of the working directory: running from the same
project directory always reconnects to the same container and its persisted
`/home/agent` state.

`--new` replaces the *container*, not the state. `/home/agent` lives in
`.agent-sandbox/state/home` (per-project, gitignored) and is deliberately kept
across `--new` — that's where agent config and history live. To throw that away
too, delete that directory by hand.

Note that a running sandbox pins the image it was created from, so after
rebuilding `agent-sandbox:latest` an existing sandbox keeps the old image until
you `--new` it.
