# Shared bats setup: an isolated project, state root, and a fake engine.
setup_sandbox_env() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export REPO_ROOT
  export LAUNCHER="$REPO_ROOT/agent-sandbox"

  export FAKE_BIN="$BATS_TEST_TMPDIR/bin"
  export FAKE_ENGINE_LOG="$BATS_TEST_TMPDIR/engine.log"
  export FAKE_ENGINE_STATE="$BATS_TEST_TMPDIR/engine-state"
  mkdir -p "$FAKE_BIN" "$FAKE_ENGINE_STATE"
  : >"$FAKE_ENGINE_LOG"

  install -m 755 "$BATS_TEST_DIRNAME/helpers/fake-engine" "$FAKE_BIN/podman"
  install -m 755 "$BATS_TEST_DIRNAME/helpers/fake-engine" "$FAKE_BIN/docker"
  # The launcher picks pasta only when it is on PATH; stub it so the default
  # network is deterministic regardless of what the test host has installed.
  printf '#!/bin/sh\nexit 0\n' >"$FAKE_BIN/pasta"
  chmod 755 "$FAKE_BIN/pasta"

  export PATH="$FAKE_BIN:$PATH"
  export AGENT_SANDBOX_LIB="$REPO_ROOT/lib"
  # gh forwarding is out of scope here and would depend on the host's ~/.config.
  export AGENT_SANDBOX_FORWARD_GH=0
  export XDG_CONFIG_HOME="$BATS_TEST_TMPDIR/xdg"
  mkdir -p "$XDG_CONFIG_HOME"
  # The launcher derives podman's socket path from XDG_RUNTIME_DIR. Point it at
  # the test tmpdir so a socket on the developer's real host cannot make these
  # tests pass, and so a test can create one that exists on no host at all.
  export XDG_RUNTIME_DIR="$BATS_TEST_TMPDIR/xdg-run"
  mkdir -p "$XDG_RUNTIME_DIR/podman"

  unset AGENT_SANDBOX_ENGINE AGENT_SANDBOX_IMAGE AGENT_SANDBOX_CMD \
        AGENT_SANDBOX_NETWORK AGENT_SANDBOX_MEMORY AGENT_SANDBOX_CPUS \
        AGENT_SANDBOX_PIDS AGENT_SANDBOX_RUNTIME AGENT_SANDBOX_ENGINE_SOCKET \
        AGENT_SANDBOX_FORWARD_SSH SSH_AUTH_SOCK

  export PROJECT="$BATS_TEST_TMPDIR/project"
  mkdir -p "$PROJECT/.agent-sandbox"
}

# State now lives per-project under .agent-sandbox/state (moved there by
# 3d29976). The launcher keys it off $(pwd), which resolves symlinks; mirror that.
project_state_dir() {
  printf '%s/.agent-sandbox/state' "$(cd "$PROJECT" && pwd)"
}

# Forget the created container so the next launch takes the fresh-create path.
forget_container() {
  rm -f "$FAKE_ENGINE_STATE/created"
}
forget_image() {
  rm -f "$FAKE_ENGINE_STATE/image-built"
}

# `! grep -q X file` CANNOT fail a bats test: POSIX says set -e is ignored for a
# pipeline prefixed with !, so the negation is evaluated and then discarded. Every
# such assertion silently passes. Use this instead when asserting an absence.
refute_log() {
  if grep -q -- "$1" "$FAKE_ENGINE_LOG"; then
    echo "expected NOT to find in engine log: $1" >&2
    return 1
  fi
}

# A real unix socket in the stubbed XDG_RUNTIME_DIR. The launcher tests -S, so
# `touch` would not satisfy it.
make_engine_socket() {
  python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' \
    "$XDG_RUNTIME_DIR/podman/podman.sock"
}

# A real unix socket standing in for a host ssh-agent, and SSH_AUTH_SOCK pointing
# at it. Like make_engine_socket, the launcher tests -S, so touch would not do.
make_ssh_agent_socket() {
  python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' \
    "$BATS_TEST_TMPDIR/ssh-agent.sock"
  export SSH_AUTH_SOCK="$BATS_TEST_TMPDIR/ssh-agent.sock"
}