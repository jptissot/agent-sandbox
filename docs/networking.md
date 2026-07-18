# Networking

Sandboxes get internet access but are isolated from **each other**, so an agent
in one project can't reach another project's sandbox. How that is achieved
depends on the engine, because a bridge network means different things to each:

- **podman**: uses `pasta` (falling back to `slirp4netns`). A podman bridge
  network is *not* an isolation boundary — netavark gives each named network its
  own subnet, but the host routes between them, so a sandbox on one bridge can
  still reach a sandbox on another by IP. Only DNS is scoped to the network.
  pasta instead gives the container its own userspace network stack NAT'd to the
  internet, with no route to other containers, the host's loopback, or the
  host's LAN address.
- **docker**: uses a per-project bridge network, since docker *does* isolate
  user-defined bridges from one another via its `DOCKER-ISOLATION-STAGE`
  iptables chains.

Override with `AGENT_SANDBOX_NETWORK` — e.g. `none` to cut network access
entirely, or a shared network name to deliberately let sandboxes talk to each
other.

## Egress allow-listing (optional, not yet wired up)

Isolation between sandboxes is not egress filtering: a sandbox can still reach
the whole internet. To add a network-policy allow-list, put a small squid or
mitmproxy container in front and set `http_proxy`/`https_proxy` env
vars in the `run` command to route through it. Ask if you want this wired into
the script — it's a natural next step but adds a second container to manage (or
one shared proxy for all sandboxes), so it's left out of the base version
deliberately. Note this composes awkwardly with pasta, which by design has no
route to a sidecar container; the proxy would need to be reachable on a
published host port.
