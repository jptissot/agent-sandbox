#!/usr/bin/env bats
#
# Real containers. Opt in with AGENT_SANDBOX_IT=1 and a built image:
#   podman build -t agent-sandbox:latest -f Containerfile .
#   AGENT_SANDBOX_IT=1 bats test/integration.bats

setup() {
  if [ "${AGENT_SANDBOX_IT:-0}" != "1" ]; then
    skip "set AGENT_SANDBOX_IT=1 to run container integration tests"
  fi
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export LAUNCHER="$REPO_ROOT/agent-sandbox"
  export AGENT_SANDBOX_FORWARD_GH=0
  export PROJECT="$BATS_TEST_TMPDIR/project"
  mkdir -p "$PROJECT/.agent-sandbox"
}

teardown() {
  if [ "${AGENT_SANDBOX_IT:-0}" = "1" ]; then
    cd "$PROJECT" 2>/dev/null && "$LAUNCHER" --new -- true >/dev/null 2>&1 || true
    local name engine
    name="agentbox-project-$(printf '%s' "$(cd "$PROJECT" && pwd)" | sha256sum | cut -c1-12)"
    engine="${AGENT_SANDBOX_ENGINE:-}"
    [ -z "$engine" ] && command -v podman >/dev/null 2>&1 && engine=podman
    [ -z "$engine" ] && command -v docker >/dev/null 2>&1 && engine=docker
    [ -n "$engine" ] && "$engine" rm -f "$name" >/dev/null 2>&1 || true
  fi
}

@test "a mounted config file is readable inside the sandbox and a seeded one is writable" {
  printf 'hello from the host\n' >"$BATS_TEST_TMPDIR/models.yml"
  printf 'seeded\n' >"$BATS_TEST_TMPDIR/settings.json"
  cat >"$PROJECT/.agent-sandbox/config.toml" <<EOF
[network]
mode = "none"

[[config]]
from = "$BATS_TEST_TMPDIR/models.yml"
to = ".omp/agent/models.yml"
mode = "mount"

[[config]]
from = "$BATS_TEST_TMPDIR/settings.json"
to = ".pi/agent/settings.json"
mode = "seed"
EOF
  cd "$PROJECT"

  run "$LAUNCHER" -- cat /home/agent/.omp/agent/models.yml
  [ "$status" -eq 0 ]
  [[ "$output" == *"hello from the host"* ]]

  # mount is read-only: the sandbox cannot corrupt the host's config
  run "$LAUNCHER" -- sh -c 'echo x >> /home/agent/.omp/agent/models.yml'
  [ "$status" -ne 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/models.yml")" = "hello from the host" ]

  # seed is writable and the host file is untouched
  run "$LAUNCHER" -- sh -c 'echo tool-wrote-this > /home/agent/.pi/agent/settings.json'
  [ "$status" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/settings.json")" = "seeded" ]
}

@test "init generates a buildable image end to end" {
  [ "${AGENT_SANDBOX_IT:-0}" = "1" ] || skip "set AGENT_SANDBOX_IT=1 to run"

  local project="$BATS_TEST_TMPDIR/it-project"
  mkdir -p "$project"
  touch "$project/go.mod"
  cd "$project"

  # Accept detected tools, pick no harness, accept.
  printf '\n\n' | "$REPO_ROOT/agent-sandbox" init
  [ -f "$project/.agent-sandbox/Containerfile" ]
  [ -f "$project/.agent-sandbox/config.toml" ]

  # The generated image must exist, run as uid 1000, and have go on PATH.
  local tag
  tag="$(grep '^image = ' "$project/.agent-sandbox/config.toml" | cut -d'"' -f2)"
  run "${AGENT_SANDBOX_ENGINE:-podman}" run --rm "$tag" id -u
  [ "$status" -eq 0 ]
  [ "$output" = "1000" ]

  run "${AGENT_SANDBOX_ENGINE:-podman}" run --rm "$tag" go version
  [ "$status" -eq 0 ]
}