# Credentials

Two convenience mechanisms let the sandbox act as you against remote hosts. Both
are grants you make on purpose; neither is a security boundary.

## SSH agent forwarding

Projects that fetch **private Go modules** (or otherwise clone over SSH) need git
inside the sandbox to authenticate. Forward your host ssh-agent — the private key
never enters the sandbox, only the agent socket:

    AGENT_SANDBOX_FORWARD_SSH=1 agent-sandbox

Or make it standing for one project, in `config.local.toml` (gitignored, so it
never forwards a teammate's agent on a clone):

    [ssh]
    forward = true

The env var wins over the file, so `AGENT_SANDBOX_FORWARD_SSH=0` disables it for
a launch. It is **off by default**: forwarding lets a live sandbox *use* your key
(as you, to any host the key reaches) while it runs — it cannot read the key, but
that is still a grant, so it is one you make on purpose. It is lower-stakes than
the engine socket (see [Security model](security-model.md#escape-hatch-the-hosts-container-engine)),
which is why a standing file toggle is allowed here and not there.

For the end-to-end private-module setup, pair it with an `[env]` block
(`GOPRIVATE` + the `GIT_CONFIG_*` https→ssh rewrite shown in
[Configuration](configuration.md)) so `go build` fetches over the forwarded
agent. The socket is a unix socket, not a network path, so this works under
`pasta` and even `network = none`.

Host-key trust: new keys are trusted on first use and recorded into a writable
`known_hosts` in the persisted home, and your host's `~/.ssh/known_hosts`, when
present, is mounted read-only as an *additional* trusted source so hosts it
already knows need no first-connect prompt. If you set your own `GIT_SSH_COMMAND`
in `[env]`, that is left untouched — the sandbox arranges none of this on top of
it.

## GitHub auth forwarding

If `~/.config/gh/hosts.yml` exists on the host, it's bind-mounted read-write
into the container so `gh`/`git push` work without a separate token. This is a convenience, not a security boundary —
disable with `AGENT_SANDBOX_FORWARD_GH=0` if you don't want it. Any sandbox with
it mounted can push as you, to any repo your token covers.
