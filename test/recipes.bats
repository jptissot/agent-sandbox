#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  RECIPES="$REPO_ROOT/lib/recipes.py"
  FIXTURES="$BATS_TEST_TMPDIR/recipes"
  mkdir -p "$FIXTURES/tool" "$FIXTURES/harness"
  # Point the user root at an empty dir so the developer's own
  # ~/.config/agent-sandbox/recipes cannot make these tests pass or fail.
  export XDG_CONFIG_HOME="$BATS_TEST_TMPDIR/xdg"
  mkdir -p "$XDG_CONFIG_HOME"
}

validate() {
  run python3 "$RECIPES" --validate --recipes "$FIXTURES"
}

@test "a minimal valid tool recipe passes" {
  cat >"$FIXTURES/tool/go.toml" <<'EOF'
name = "go"
description = "Go toolchain"
packages = ["golang"]
EOF
  validate
  [ "$status" -eq 0 ]
}

@test "a harness recipe without cmd is rejected" {
  # init reads recipe["cmd"] to write config.toml's cmd, so a harness without one
  # is not a lax recipe, it is a crash waiting for whoever selects it.
  cat >"$FIXTURES/harness/pi.toml" <<'EOF'
name = "pi"
description = "pi agent CLI"
install = "npm install -g @pi/cli"
EOF
  validate
  [ "$status" -eq 2 ]
  [[ "$output" == *"missing required key 'cmd'"* ]]
}

@test "a tool recipe without cmd is fine" {
  cat >"$FIXTURES/tool/go.toml" <<'EOF'
name = "go"
description = "Go toolchain"
packages = ["golang"]
EOF
  validate
  [ "$status" -eq 0 ]
}

@test "a minimal valid harness recipe passes" {
  cat >"$FIXTURES/harness/pi.toml" <<'EOF'
name = "pi"
description = "pi agent CLI"
cmd = ["pi"]
install = "npm install -g @pi/cli"
EOF
  validate
  [ "$status" -eq 0 ]
}

@test "a recipe missing description is rejected" {
  cat >"$FIXTURES/tool/go.toml" <<'EOF'
name = "go"
EOF
  validate
  [ "$status" -eq 2 ]
  [[ "$output" == *"missing required key 'description'"* ]]
}

@test "name must match the filename" {
  cat >"$FIXTURES/tool/go.toml" <<'EOF'
name = "golang"
description = "Go toolchain"
EOF
  validate
  [ "$status" -eq 2 ]
  [[ "$output" == *"name 'golang' does not match filename 'go'"* ]]
}

@test "an unknown key is rejected" {
  cat >"$FIXTURES/tool/go.toml" <<'EOF'
name = "go"
description = "Go toolchain"
bogus = 1
EOF
  validate
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown key 'bogus'"* ]]
}

@test "cmd is rejected on a tool recipe" {
  cat >"$FIXTURES/tool/go.toml" <<'EOF'
name = "go"
description = "Go toolchain"
cmd = ["go"]
EOF
  validate
  [ "$status" -eq 2 ]
  [[ "$output" == *"'cmd' is only valid on a harness recipe"* ]]
}

@test "detect is rejected on a harness recipe" {
  cat >"$FIXTURES/harness/pi.toml" <<'EOF'
name = "pi"
description = "pi agent CLI"
cmd = ["pi"]
detect = ["pi.toml"]
EOF
  validate
  [ "$status" -eq 2 ]
  [[ "$output" == *"'detect' is only valid on a tool recipe"* ]]
}

@test "user must be root or agent" {
  cat >"$FIXTURES/tool/go.toml" <<'EOF'
name = "go"
description = "Go toolchain"
install = "true"
user = "nobody"
EOF
  validate
  [ "$status" -eq 2 ]
  [[ "$output" == *'user must be "root" or "agent"'* ]]
}

@test "an env value under /home is rejected" {
  cat >"$FIXTURES/tool/bun.toml" <<'EOF'
name = "bun"
description = "Bun JS runtime"
install = "curl -fsSL https://bun.sh/install | bash"
env = { BUN_INSTALL = "/home/agent/.bun" }
EOF
  validate
  [ "$status" -eq 2 ]
  [[ "$output" == *"points under /home"* ]]
}

@test "a runtime_env value under /home is accepted" {
  # The /home guard exists for build-time install destinations, which the
  # persisted-home mount hides at run time. runtime_env is the opposite case:
  # nothing writes it during build, and at run time /home/agent is the one
  # writable, persisted place a cache can live under a --read-only root.
  cat >"$FIXTURES/tool/bun.toml" <<'EOF'
name = "bun"
description = "Bun JS runtime"
install = "curl -fsSL https://bun.sh/install | bash"
env = { BUN_INSTALL = "/usr/local" }
runtime_env = { BUN_INSTALL_CACHE_DIR = "/home/agent/.bun/install/cache" }
EOF
  validate
  [ "$status" -eq 0 ]
}

@test "runtime_env must be a table of strings" {
  cat >"$FIXTURES/tool/bun.toml" <<'EOF'
name = "bun"
description = "Bun JS runtime"
runtime_env = { BUN_INSTALL_CACHE_DIR = 42 }
EOF
  validate
  [ "$status" -eq 2 ]
  [[ "$output" == *"runtime_env must be a table of strings"* ]]
}

@test "a config entry with a bad mode is rejected" {
  cat >"$FIXTURES/harness/pi.toml" <<'EOF'
name = "pi"
description = "pi agent CLI"
cmd = ["pi"]
[[config]]
from = "~/.pi/agent/models.json"
to = ".pi/agent/models.json"
mode = "symlink"
EOF
  validate
  [ "$status" -eq 2 ]
  [[ "$output" == *'mode must be "mount" or "seed"'* ]]
}

@test "a name used by both a tool and a harness is rejected" {
  # `needs` refers to recipes by bare name, and load_all keys by name, so a
  # collision across kinds does not fail — one silently disappears from the menu.
  cat >"$FIXTURES/tool/pi.toml" <<'EOF'
name = "pi"
description = "a tool that happens to be called pi"
EOF
  cat >"$FIXTURES/harness/pi.toml" <<'EOF'
name = "pi"
description = "pi agent CLI"
cmd = ["pi"]
EOF
  validate
  [ "$status" -eq 2 ]
  [[ "$output" == *"used by both"* ]]
}

@test "a user recipe overrides a shipped one with the same name" {
  cat >"$FIXTURES/tool/go.toml" <<'EOF'
name = "go"
description = "shipped"
EOF
  local override="$BATS_TEST_TMPDIR/override"
  mkdir -p "$override/tool"
  cat >"$override/tool/go.toml" <<'EOF'
name = "go"
description = "overridden"
EOF
  # Baseline: shipped recipes plus the override's go, with no fixture.
  run python3 "$RECIPES" --validate --recipes "$override"
  [ "$status" -eq 0 ]
  local baseline="$output"
  # With the fixture added, the count must stay the same: the fixture's go
  # was collapsed onto the override's go, not appended as a second recipe.
  run python3 "$RECIPES" --validate --recipes "$FIXTURES" --recipes "$override"
  [ "$status" -eq 0 ]
  [ "$output" = "$baseline" ]
}

@test "needs pulls in a dependency, dependency first" {
  cat >"$FIXTURES/tool/node.toml" <<'EOF'
name = "node"
description = "Node.js + npm"
packages = ["nodejs", "npm"]
EOF
  cat >"$FIXTURES/harness/pi.toml" <<'EOF'
name = "pi"
description = "pi agent CLI"
cmd = ["pi"]
needs = ["node"]
install = "npm install -g @pi/cli"
EOF
  run python3 "$RECIPES" --resolve pi --recipes "$FIXTURES"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "node" ]
  [ "${lines[1]}" = "pi" ]
}

@test "needs is transitive and deduplicated" {
  cat >"$FIXTURES/tool/node.toml" <<'EOF'
name = "node"
description = "Node.js + npm"
EOF
  cat >"$FIXTURES/tool/npx.toml" <<'EOF'
name = "npx"
description = "npx"
needs = ["node"]
EOF
  cat >"$FIXTURES/harness/pi.toml" <<'EOF'
name = "pi"
description = "pi agent CLI"
cmd = ["pi"]
needs = ["node", "npx"]
EOF
  run python3 "$RECIPES" --resolve pi --recipes "$FIXTURES"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
  [ "${lines[0]}" = "node" ]
  [ "${lines[1]}" = "npx" ]
  [ "${lines[2]}" = "pi" ]
}

@test "an unknown needs target is rejected" {
  cat >"$FIXTURES/harness/pi.toml" <<'EOF'
name = "pi"
description = "pi agent CLI"
cmd = ["pi"]
needs = ["nope"]
EOF
  run python3 "$RECIPES" --resolve pi --recipes "$FIXTURES"
  [ "$status" -eq 2 ]
  [[ "$output" == *"needs unknown recipe 'nope'"* ]]
}

@test "a needs cycle is rejected" {
  cat >"$FIXTURES/tool/a.toml" <<'EOF'
name = "a"
description = "a"
needs = ["b"]
EOF
  cat >"$FIXTURES/tool/b.toml" <<'EOF'
name = "b"
description = "b"
needs = ["a"]
EOF
  run python3 "$RECIPES" --resolve a --recipes "$FIXTURES"
  [ "$status" -eq 2 ]
  [[ "$output" == *"cycle"* ]]
}

@test "detect matches a marker file at the project root" {
  cat >"$FIXTURES/tool/go.toml" <<'EOF'
name = "go"
description = "Go toolchain"
detect = ["go.mod", "go.sum"]
EOF
  local project="$BATS_TEST_TMPDIR/project"
  mkdir -p "$project"
  touch "$project/go.mod"
  run python3 "$RECIPES" --detect "$project" --recipes "$FIXTURES"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'go\tgo.mod')" ]
}

@test "detect does not walk subdirectories" {
  cat >"$FIXTURES/tool/go.toml" <<'EOF'
name = "go"
description = "Go toolchain"
detect = ["go.mod"]
EOF
  local project="$BATS_TEST_TMPDIR/project"
  mkdir -p "$project/vendor/example.com/pkg"
  touch "$project/vendor/example.com/pkg/go.mod"
  run python3 "$RECIPES" --detect "$project" --recipes "$FIXTURES"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
}

@test "detect ignores harness recipes" {
  cat >"$FIXTURES/harness/pi.toml" <<'EOF'
name = "pi"
description = "pi agent CLI"
cmd = ["pi"]
EOF
  local project="$BATS_TEST_TMPDIR/project"
  mkdir -p "$project"
  run python3 "$RECIPES" --detect "$project" --recipes "$FIXTURES"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
}

# Unlike the fixture tests above, these run against the real lib/recipes/.
@test "every shipped recipe is valid" {
  run python3 "$RECIPES" --validate
  [ "$status" -eq 0 ]
}

@test "a shipped harness resolves through its tool dependency" {
  # claude-code, not pi: pi installs standalone now, so it can no longer be the
  # recipe that proves needs resolves against the real lib/recipes/ rather than
  # the fixtures above.
  run python3 "$RECIPES" --resolve claude-code
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "node" ]
  [ "${lines[1]}" = "claude-code" ]
}

@test "shipped pi installs standalone" {
  run python3 "$RECIPES" --resolve pi
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "pi" ]
  [ "${#lines[@]}" -eq 1 ]
}

@test "a shipped client exists for the engine socket to be useful" {
  # AGENT_SANDBOX_ENGINE_SOCKET mounts the socket and sets DOCKER_HOST, but the
  # base image ships no container client — testcontainers speaks HTTP and needs
  # none, a human typing `docker ps` does.
  run python3 "$RECIPES" --resolve docker-cli
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "docker-cli" ]
}

@test "the shipped bun recipe caches installs on a writable path" {
  # --read-only leaves only /tmp and the /home/agent mount writable. Bun derives
  # its install cache from $BUN_INSTALL when BUN_INSTALL_CACHE_DIR is unset, so
  # BUN_INSTALL=/usr/local alone lands the cache on the read-only root and every
  # `bun install` dies with "unable to write files to tempdir: ReadOnlyFileSystem".
  run python3 -c '
import sys, tomllib
with open(sys.argv[1], "rb") as f:
    recipe = tomllib.load(f)
cache = recipe.get("runtime_env", {}).get("BUN_INSTALL_CACHE_DIR", "")
print(cache)
sys.exit(0 if cache.startswith("/home/agent/") else 1)
' "$REPO_ROOT/lib/recipes/tool/bun.toml"
  [ "$status" -eq 0 ]
}

@test "the shipped bun recipe detects a modern bun.lock project" {
  # Bun 1.2 made the text lockfile `bun.lock` the default and the binary
  # `bun.lockb` opt-in, so a freshly created project carries only bun.lock. If
  # detect misses it, init never pre-selects bun and a bare-Enter run installs
  # nothing.
  local project="$BATS_TEST_TMPDIR/bun-project"
  mkdir -p "$project"
  touch "$project/bun.lock"
  run python3 "$RECIPES" --detect "$project"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'bun\tbun.lock')" ]
}

@test "the shipped go recipe puts go-installed binaries on PATH" {
  # `go install` drops binaries in ~/go/bin. Nothing else adds that to PATH, so a
  # tool built there is invisible at a prompt and in the agent's non-interactive
  # bash alike. runtime_env becomes image ENV, which every process inherits.
  run python3 -c '
import sys, tomllib
with open(sys.argv[1], "rb") as f:
    recipe = tomllib.load(f)
path = recipe.get("runtime_env", {}).get("PATH", "")
print(path)
sys.exit(0 if "/home/agent/go/bin" in path else 1)
' "$REPO_ROOT/lib/recipes/tool/go.toml"
  [ "$status" -eq 0 ]
}

@test "the base Containerfile ships no per-project runtime" {
  ! grep -qE '(^|[[:space:]])nodejs([[:space:]]|$)' "$REPO_ROOT/Containerfile"
  ! grep -qE '(^|[[:space:]])npm([[:space:]]|$)' "$REPO_ROOT/Containerfile"
  ! grep -qE '(^|[[:space:]])python3([[:space:]]|$)' "$REPO_ROOT/Containerfile"
}

@test "the base Containerfile keeps what recipes need to run" {
  grep -q 'curl' "$REPO_ROOT/Containerfile"
  grep -q 'ca-certificates' "$REPO_ROOT/Containerfile"
  grep -q 'useradd -m -u 1000' "$REPO_ROOT/Containerfile"
}

@test "the base Containerfile ships tmux for the external-supervisor channel" {
  grep -q 'tmux' "$REPO_ROOT/Containerfile"
}