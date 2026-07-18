#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  INIT="$REPO_ROOT/lib/init.py"
  PROJECT="$BATS_TEST_TMPDIR/project"
  mkdir -p "$PROJECT"
  # Isolate from the developer's own recipes and their real home: the skip rule
  # reads $HOME, so a test host with ~/.pi configured must not change outcomes.
  export XDG_CONFIG_HOME="$BATS_TEST_TMPDIR/xdg"
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$XDG_CONFIG_HOME" "$HOME"
  FIXTURES="$BATS_TEST_TMPDIR/recipes"
  mkdir -p "$FIXTURES/tool" "$FIXTURES/harness"
}

# Drive init with answers on stdin. Every prompt accepts a bare Enter, so a
# string of newlines takes every default.
init_with() {
  run bash -c "printf '%s' \"\$1\" | python3 '$INIT' --project '$PROJECT' \
    --image-tag 'agent-sandbox-project-abc123:latest' --recipes '$FIXTURES' ${2:-}" _ "$1"
}

@test "init writes a .gitignore that ignores the whole directory by default" {
  init_with $'\n\n'
  [ "$status" -eq 0 ]
  local gi="$PROJECT/.agent-sandbox/.gitignore"
  # Local-only by default: one glob covers config.local.toml, env and state/.
  grep -qx '\*' "$gi"
  # Sharing is opt-in: the shareable files are offered commented out, never live.
  grep -qx '#!.gitignore' "$gi"
  grep -qx '#!Containerfile' "$gi"
  grep -qx '#!config.toml' "$gi"
  # The local half is never re-included.
  ! grep -qx '!config.local.toml' "$gi"
  ! grep -qx '!env' "$gi"
}

@test "init refuses a hand-written config.toml that has no [init]" {
  # A config.toml without [init] was not written by `agent-sandbox init`, so
  # nothing records which harnesses the project uses. The refusal names the
  # same --force that spec 1 documented for any existing config.toml.
  mkdir -p "$PROJECT/.agent-sandbox"
  echo 'image = "hand-written:latest"' >"$PROJECT/.agent-sandbox/config.toml"
  init_with $'\n\n'
  [ "$status" -eq 1 ]
  [[ "$output" == *"[init]"* ]]
  [[ "$output" == *"--force"* ]]
  # The existing file must survive a refusal untouched.
  grep -q 'hand-written:latest' "$PROJECT/.agent-sandbox/config.toml"
}

@test "init refuses when Containerfile already exists" {
  mkdir -p "$PROJECT/.agent-sandbox"
  echo 'FROM scratch' >"$PROJECT/.agent-sandbox/Containerfile"
  init_with $'\n\n'
  [ "$status" -eq 1 ]
  [[ "$output" == *"already exists"* ]]
}

@test "--force keeps a .bak of each file it will replace" {
  mkdir -p "$PROJECT/.agent-sandbox"
  echo 'image = "hand-written:latest"' >"$PROJECT/.agent-sandbox/config.toml"
  echo 'FROM scratch' >"$PROJECT/.agent-sandbox/Containerfile"
  init_with $'\n\n' "--force"
  [ "$status" -eq 0 ]
  grep -q 'hand-written:latest' "$PROJECT/.agent-sandbox/config.toml.bak"
  grep -q 'FROM scratch' "$PROJECT/.agent-sandbox/Containerfile.bak"
}

# A fixture set mirroring the shipped recipes' shape, so these tests assert
# generation and not the contents of lib/recipes/.
seed_fixtures() {
  cat >"$FIXTURES/tool/go.toml" <<'EOF'
name = "go"
description = "Go toolchain"
detect = ["go.mod"]
packages = ["golang"]
EOF
  cat >"$FIXTURES/tool/node.toml" <<'EOF'
name = "node"
description = "Node.js + npm"
detect = ["package.json"]
packages = ["nodejs", "npm"]
EOF
  cat >"$FIXTURES/tool/bun.toml" <<'EOF'
name = "bun"
description = "Bun JS runtime"
detect = ["bun.lockb"]
env = { BUN_INSTALL = "/usr/local" }
runtime_env = { BUN_INSTALL_CACHE_DIR = "/home/agent/.bun/install/cache" }
install = "curl -fsSL https://bun.sh/install | bash"
EOF
  cat >"$FIXTURES/tool/python3.toml" <<'EOF'
name = "python3"
description = "Python 3 + pip"
detect = ["requirements.txt"]
packages = ["python3", "python3-pip"]
EOF
  cat >"$FIXTURES/tool/rust.toml" <<'EOF'
name = "rust"
description = "Rust toolchain (rustc + cargo)"
detect = ["Cargo.toml"]
packages = ["rust", "cargo"]
EOF
  cat >"$FIXTURES/harness/claude-code.toml" <<'EOF'
name = "claude-code"
description = "Claude Code CLI"
cmd = ["claude"]
needs = ["node"]
install = "npm install -g @anthropic-ai/claude-code"
EOF
  cat >"$FIXTURES/harness/omp.toml" <<'EOF'
name = "omp"
description = "omp agent CLI"
cmd = ["omp"]
needs = ["node"]
install = "npm install -g @anthropic-ai/omp"
EOF
  cat >"$FIXTURES/harness/opencode.toml" <<'EOF'
name = "opencode"
description = "opencode CLI"
cmd = ["opencode"]
needs = ["node"]
install = "npm install -g @anthropic-ai/opencode"
EOF
  cat >"$FIXTURES/harness/pi.toml" <<'EOF'
name = "pi"
description = "pi agent CLI"
cmd = ["pi"]
needs = ["node"]
install = "npm install -g @pi/cli"
EOF
}

@test "detected tools are preselected and generate one dnf line" {
  seed_fixtures
  touch "$PROJECT/go.mod" "$PROJECT/package.json"
  # Enter: accept detected tools. "4": pick pi. Enter: accept default harness.
  init_with $'\n4\n\n'
  [ "$status" -eq 0 ]
  grep -q 'FROM agent-sandbox-base:latest' "$PROJECT/.agent-sandbox/Containerfile"
  grep -q '^RUN dnf install -y golang nodejs npm && dnf clean all$' \
    "$PROJECT/.agent-sandbox/Containerfile"
}

@test "init reports the marker that caused each preselection" {
  seed_fixtures
  touch "$PROJECT/go.mod"
  init_with $'\n4\n\n'
  [ "$status" -eq 0 ]
  [[ "$output" == *"go.mod"* ]]
  [[ "$output" == *"-> go"* ]]
}

@test "an undetected tool is not installed" {
  seed_fixtures
  touch "$PROJECT/go.mod"
  init_with $'\n4\n\n'
  [ "$status" -eq 0 ]
  ! grep -q 'bun' "$PROJECT/.agent-sandbox/Containerfile"
}

@test "needs pulls node in even when undetected, dependency first" {
  seed_fixtures
  # No package.json: node is not detected. pi needs it anyway.
  touch "$PROJECT/go.mod"
  init_with $'\n4\n\n'
  [ "$status" -eq 0 ]
  grep -q 'nodejs npm' "$PROJECT/.agent-sandbox/Containerfile"
  [[ "$output" == *"pi requires node"* ]]
}

@test "env is emitted as ENV before the recipe's RUN" {
  seed_fixtures
  touch "$PROJECT/bun.lockb"
  init_with $'\n4\n\n'
  [ "$status" -eq 0 ]
  local env_line run_line
  env_line="$(grep -n '^ENV BUN_INSTALL=/usr/local$' "$PROJECT/.agent-sandbox/Containerfile" | cut -d: -f1)"
  run_line="$(grep -n 'bun.sh/install' "$PROJECT/.agent-sandbox/Containerfile" | cut -d: -f1)"
  [ -n "$env_line" ]
  [ "$env_line" -lt "$run_line" ]
}

@test "runtime_env is emitted as ENV alongside env" {
  seed_fixtures
  touch "$PROJECT/bun.lockb"
  init_with $'\n4\n\n'
  [ "$status" -eq 0 ]
  local cache_line run_line
  cache_line="$(grep -n '^ENV BUN_INSTALL_CACHE_DIR=/home/agent/.bun/install/cache$' \
    "$PROJECT/.agent-sandbox/Containerfile" | cut -d: -f1)"
  run_line="$(grep -n 'bun.sh/install' "$PROJECT/.agent-sandbox/Containerfile" | cut -d: -f1)"
  [ -n "$cache_line" ]
  [ "$cache_line" -lt "$run_line" ]
}

@test "the generated Containerfile ends as USER agent" {
  seed_fixtures
  touch "$PROJECT/go.mod"
  init_with $'\n4\n\n'
  [ "$status" -eq 0 ]
  [ "$(tail -n1 "$PROJECT/.agent-sandbox/Containerfile")" = "USER agent" ]
}

@test "installs run as root by default" {
  seed_fixtures
  touch "$PROJECT/package.json"
  init_with $'\n4\n\n'
  [ "$status" -eq 0 ]
  # USER root must precede the npm -g line, which EACCESes as agent.
  local root_line npm_line
  root_line="$(grep -n '^USER root$' "$PROJECT/.agent-sandbox/Containerfile" | head -1 | cut -d: -f1)"
  npm_line="$(grep -n 'npm install -g' "$PROJECT/.agent-sandbox/Containerfile" | cut -d: -f1)"
  [ "$root_line" -lt "$npm_line" ]
}

@test "toggling a number deselects a detected tool" {
  seed_fixtures
  touch "$PROJECT/go.mod" "$PROJECT/package.json"
  # "2" toggles go off (menu: 1=bun 2=go 3=node 4=python3 5=rust).
  init_with $'2\n\n4\n\n'
  [ "$status" -eq 0 ]
  ! grep -q 'golang' "$PROJECT/.agent-sandbox/Containerfile"
}
seed_config_fixtures() {
  seed_fixtures
  # These tests exercise the config entry / skip rule, so the menu is exactly the
  # two harnesses that carry [[config]] sections. --recipes replaces discovery,
  # so the fixtures root IS the recipe set: deleting a file removes it from the
  # menu, and nothing shipped leaks in.
  rm -f "$FIXTURES/harness/claude-code.toml" "$FIXTURES/harness/opencode.toml"
  cat >"$FIXTURES/harness/pi.toml" <<'EOF'
name = "pi"
description = "pi agent CLI"
cmd = ["pi"]
needs = ["node"]
install = "npm install -g @pi/cli"
[[config]]
from = "~/.pi/agent/models.json"
to = ".pi/agent/models.json"
mode = "mount"
[[config]]
from = "~/.pi/agent/settings.json"
to = ".pi/agent/settings.json"
mode = "seed"
EOF
  cat >"$FIXTURES/harness/omp.toml" <<'EOF'
name = "omp"
description = "omp agent CLI"
cmd = ["omp"]
install = "curl -fsSL https://omp.sh/install.sh | bash"
[[config]]
from = "~/.omp/agent/models.yml"
to = ".omp/agent/models.yml"
mode = "mount"
EOF
}

# Menus are alphabetical, which fixes every number used below:
#   tools:     1=bun  2=go  3=node
#   harnesses: 1=omp  2=pi
# prompt_choice only appears when more than one harness is selected.

@test "config.toml carries the image tag and the default harness cmd" {
  seed_config_fixtures
  touch "$PROJECT/go.mod"
  # tools: accept. harnesses: toggle omp+pi, accept. choice: Enter = first = omp.
  init_with $'\n1 2\n\n\n'
  [ "$status" -eq 0 ]
  grep -q '^image = "agent-sandbox-project-abc123:latest"$' "$PROJECT/.agent-sandbox/config.toml"
  grep -q '^cmd   = \["omp"\]$' "$PROJECT/.agent-sandbox/config.toml"
}

@test "choosing a non-default harness sets cmd to it" {
  seed_config_fixtures
  touch "$PROJECT/go.mod"
  # Same as above, but "2" at the choice prompt picks pi.
  init_with $'\n1 2\n\n2\n'
  [ "$status" -eq 0 ]
  grep -q '^cmd   = \["pi"\]$' "$PROJECT/.agent-sandbox/config.toml"
}

@test "one harness selected skips the choice prompt" {
  seed_config_fixtures
  touch "$PROJECT/go.mod"
  # Only three answers, and no fourth is consumed: asking which of one harness to
  # default to is a question with one answer.
  init_with $'\n2\n\n'
  [ "$status" -eq 0 ]
  grep -q '^cmd   = \["pi"\]$' "$PROJECT/.agent-sandbox/config.toml"
}

@test "a config entry whose host file exists is emitted unexpanded" {
  seed_config_fixtures
  mkdir -p "$HOME/.pi/agent"
  echo '{}' >"$HOME/.pi/agent/models.json"
  touch "$PROJECT/go.mod"
  init_with $'\n2\n\n'
  [ "$status" -eq 0 ]
  grep -q '^from = "~/.pi/agent/models.json"$' "$PROJECT/.agent-sandbox/config.local.toml"
  grep -q '^to   = ".pi/agent/models.json"$' "$PROJECT/.agent-sandbox/config.local.toml"
  grep -q '^mode = "mount"$' "$PROJECT/.agent-sandbox/config.local.toml"
}

@test "a config entry whose host file is missing is skipped and reported" {
  seed_config_fixtures
  mkdir -p "$HOME/.pi/agent"
  echo '{}' >"$HOME/.pi/agent/models.json"
  # No settings.json on this host.
  touch "$PROJECT/go.mod"
  init_with $'\n2\n\n'
  [ "$status" -eq 0 ]
  grep -q 'models.json' "$PROJECT/.agent-sandbox/config.local.toml"
  ! grep -q 'settings.json' "$PROJECT/.agent-sandbox/config.local.toml"
  [[ "$output" == *"skipped"* ]]
  [[ "$output" == *"settings.json"* ]]
}

@test "a harness with no host config at all still installs" {
  seed_config_fixtures
  touch "$PROJECT/go.mod"
  # omp only; this host has no ~/.omp at all.
  init_with $'\n1\n\n'
  [ "$status" -eq 0 ]
  # omp is in the image...
  grep -q 'omp.sh/install.sh' "$PROJECT/.agent-sandbox/Containerfile"
  # ...but contributes no [[config]], so the launch is not broken by it.
  ! grep -q '\[\[config\]\]' "$PROJECT/.agent-sandbox/config.toml"
}

@test "--force replaces a hand-written config.toml" {
  seed_config_fixtures
  mkdir -p "$PROJECT/.agent-sandbox"
  echo 'image = "hand-written:latest"' >"$PROJECT/.agent-sandbox/config.toml"
  touch "$PROJECT/go.mod"
  init_with $'\n2\n\n' "--force"
  [ "$status" -eq 0 ]
  grep -q 'hand-written:latest' "$PROJECT/.agent-sandbox/config.toml.bak"
  ! grep -q 'hand-written:latest' "$PROJECT/.agent-sandbox/config.toml"
  grep -q 'agent-sandbox-project-abc123:latest' "$PROJECT/.agent-sandbox/config.toml"
}

@test "the generated config.toml is accepted by the real parser" {
  seed_config_fixtures
  mkdir -p "$HOME/.pi/agent"
  echo '{}' >"$HOME/.pi/agent/models.json"
  echo '{}' >"$HOME/.pi/agent/settings.json"
  touch "$PROJECT/go.mod"
  init_with $'\n2\n\n'
  [ "$status" -eq 0 ]
  # The whole point of spec 1 not touching parse-config.py: what init writes must
  # already be valid to the parser as it stands. If this test needs the parser
  # changed to pass, the work has drifted into spec 2.
  run python3 "$REPO_ROOT/lib/parse-config.py" "$PROJECT/.agent-sandbox/config.toml"
  [ "$status" -eq 0 ]
}

@test "[[config]] goes to the local file, never the shared one" {
  seed_config_fixtures
  mkdir -p "$HOME/.pi/agent"
  echo '{}' >"$HOME/.pi/agent/models.json"
  touch "$PROJECT/go.mod"
  init_with $'\n2\n\n'
  [ "$status" -eq 0 ]
  ! grep -q '\[\[config\]\]' "$PROJECT/.agent-sandbox/config.toml"
  grep -q '\[\[config\]\]' "$PROJECT/.agent-sandbox/config.local.toml"
  grep -q '^from = "~/.pi/agent/models.json"$' "$PROJECT/.agent-sandbox/config.local.toml"
}

@test "the shared config records what init selected in [init]" {
  seed_config_fixtures
  touch "$PROJECT/go.mod" "$PROJECT/package.json"
  # tools: accept go+node. harnesses: omp+pi. choice: Enter = omp.
  init_with $'\n1 2\n\n\n'
  [ "$status" -eq 0 ]
  local cfg="$PROJECT/.agent-sandbox/config.toml"
  grep -q '^\[init\]' "$cfg"
  grep -q '^tools     = \["go", "node"\]$' "$cfg"
  grep -q '^harnesses = \["omp", "pi"\]$' "$cfg"
  grep -q '^default   = "omp"$' "$cfg"
}

@test "both generated config files are accepted by the real parser" {
  seed_config_fixtures
  mkdir -p "$HOME/.pi/agent"
  echo '{}' >"$HOME/.pi/agent/models.json"
  echo '{}' >"$HOME/.pi/agent/settings.json"
  touch "$PROJECT/go.mod"
  init_with $'\n2\n\n'
  [ "$status" -eq 0 ]
  # Placement is enforced by the parser, so this fails loudly if init put a
  # host path in the shared file or [init] in the local one.
  run python3 "$REPO_ROOT/lib/parse-config.py" \
    "$PROJECT/.agent-sandbox/config.toml" "$PROJECT/.agent-sandbox/config.local.toml"
  [ "$status" -eq 0 ]
}

@test "a project with no harness still gets a valid shared config" {
  seed_config_fixtures
  touch "$PROJECT/go.mod"
  init_with $'\n\n'
  [ "$status" -eq 0 ]
  grep -q '^cmd   = \["agent"\]$' "$PROJECT/.agent-sandbox/config.toml"
  grep -q '^harnesses = \[\]$' "$PROJECT/.agent-sandbox/config.toml"
  # No default to record when nothing was picked.
  ! grep -q '^default' "$PROJECT/.agent-sandbox/config.toml"
}

# --- local mode ---
# Simulate dev B: the shared half is committed, the local half is not.
seed_shared_only() {
  seed_config_fixtures
  mkdir -p "$PROJECT/.agent-sandbox"
  cat >"$PROJECT/.agent-sandbox/config.toml" <<'EOF'
# generated by `agent-sandbox init` — shared; safe to commit
image = "agent-sandbox-myapp-deadbeefcafe:latest"
cmd   = ["pi"]

[init]
tools     = ["go", "node"]
harnesses = ["omp", "pi"]
default   = "pi"
EOF
  echo 'FROM agent-sandbox-base:latest' >"$PROJECT/.agent-sandbox/Containerfile"
}

@test "local mode writes only config.local.toml and exits 3" {
  seed_shared_only
  mkdir -p "$HOME/.pi/agent"
  echo '{}' >"$HOME/.pi/agent/models.json"
  init_with ""
  [ "$status" -eq 3 ]
  grep -q '\[\[config\]\]' "$PROJECT/.agent-sandbox/config.local.toml"
  # The shared half is untouched.
  grep -q 'agent-sandbox-myapp-deadbeefcafe:latest' "$PROJECT/.agent-sandbox/config.toml"
  grep -q '^FROM agent-sandbox-base:latest$' "$PROJECT/.agent-sandbox/Containerfile"
}

@test "local mode reads [init] and asks nothing" {
  seed_shared_only
  mkdir -p "$HOME/.pi/agent"
  echo '{}' >"$HOME/.pi/agent/models.json"
  init_with ""
  [ "$status" -eq 3 ]
  [[ "$output" == *"project uses omp, pi"* ]]
  [[ "$output" == *"default: pi"* ]]
  # No prompt: every shared answer is already made.
  [[ "$output" != *"Type numbers to toggle"* ]]
}

@test "local mode applies the skip rule per host" {
  seed_shared_only
  mkdir -p "$HOME/.pi/agent"
  echo '{}' >"$HOME/.pi/agent/models.json"
  # No ~/.omp on this host, and no pi settings.json.
  init_with ""
  [ "$status" -eq 3 ]
  grep -q 'models.json' "$PROJECT/.agent-sandbox/config.local.toml"
  ! grep -q 'omp' "$PROJECT/.agent-sandbox/config.local.toml"
  [[ "$output" == *"skipped"* ]]
}

@test "local mode points at the Containerfile rather than building it" {
  seed_shared_only
  init_with ""
  [ "$status" -eq 3 ]
  [[ "$output" == *"runs shell at build time"* ]]
  [[ "$output" == *"--build"* ]]
}

@test "local mode writes .gitignore when dev A forgot to commit it" {
  seed_shared_only
  rm -f "$PROJECT/.agent-sandbox/.gitignore"
  init_with ""
  [ "$status" -eq 3 ]
  grep -qx '\*' "$PROJECT/.agent-sandbox/.gitignore"
}

@test "local mode refuses when config.local.toml already exists" {
  seed_shared_only
  echo '# mine' >"$PROJECT/.agent-sandbox/config.local.toml"
  init_with ""
  [ "$status" -eq 1 ]
  [[ "$output" == *"already exists"* ]]
  grep -q '^# mine$' "$PROJECT/.agent-sandbox/config.local.toml"
}

@test "--force on a shared project redoes the project setup, not the local half" {
  # --force always means full mode: it is spec 1's "redo the setup", and the
  # setup is the project's. Regenerating your own local half is `rm` + `init`.
  seed_shared_only
  touch "$PROJECT/go.mod"
  init_with $'\n2\n\n' "--force"
  [ "$status" -eq 0 ]   # full mode, not 3
  grep -q 'agent-sandbox-myapp-deadbeefcafe:latest' \
    "$PROJECT/.agent-sandbox/config.toml.bak"
  grep -q 'agent-sandbox-project-abc123:latest' "$PROJECT/.agent-sandbox/config.toml"
}

@test "a shared config with no [init] is rejected by name" {
  seed_config_fixtures
  mkdir -p "$PROJECT/.agent-sandbox"
  echo 'image = "hand-written:latest"' >"$PROJECT/.agent-sandbox/config.toml"
  init_with ""
  [ "$status" -eq 1 ]
  [[ "$output" == *"[init]"* ]]
  # And it names the way out, which is the same --force spec 1 documented.
  [[ "$output" == *"--force"* ]]
}

# --- Non-interactive selection flags ---
# A flag stands in for a prompt, so bats can drive init without piping numbers.
# The picker is never reached here (stdin is a pipe, not a tty), which is exactly
# the fallback contract these flags share with the numbered prompt.

@test "--tools/--harness/--default select without any prompt" {
  seed_fixtures
  init_with "" "--tools go,node --harness pi --default pi"
  [ "$status" -eq 0 ]
  [[ "$output" != *"Type numbers to toggle"* ]]
  [[ "$output" != *"Harnesses:"* ]]
  grep -q '^cmd   = \["pi"\]$' "$PROJECT/.agent-sandbox/config.toml"
  grep -q '^tools     = \["go", "node"\]$' "$PROJECT/.agent-sandbox/config.toml"
  grep -q '^harnesses = \["pi"\]$' "$PROJECT/.agent-sandbox/config.toml"
  grep -q '^default   = "pi"$' "$PROJECT/.agent-sandbox/config.toml"
  grep -q '^RUN dnf install -y golang nodejs npm && dnf clean all$' \
    "$PROJECT/.agent-sandbox/Containerfile"
}

@test "a --harness flag skips only its prompt; tools is still asked" {
  seed_fixtures
  touch "$PROJECT/go.mod"
  # No --tools: the tools prompt runs and a bare Enter accepts the detected go.
  init_with $'\n' "--harness pi"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Tools to install:"* ]]
  [[ "$output" != *"Harnesses:"* ]]
  grep -q '^cmd   = \["pi"\]$' "$PROJECT/.agent-sandbox/config.toml"
  grep -q 'golang' "$PROJECT/.agent-sandbox/Containerfile"
}

@test "one harness from a flag needs no default prompt" {
  seed_fixtures
  init_with "" "--harness pi"
  [ "$status" -eq 0 ]
  grep -q '^default   = "pi"$' "$PROJECT/.agent-sandbox/config.toml"
}

@test "an unknown --tools name is rejected by name" {
  seed_fixtures
  init_with "" "--tools nope"
  [ "$status" -eq 2 ]
  [[ "$output" == *"no tool recipe named 'nope'"* ]]
  [ ! -e "$PROJECT/.agent-sandbox/config.toml" ]
}

@test "naming a harness with --tools is rejected (wrong kind)" {
  seed_fixtures
  init_with "" "--tools pi"
  [ "$status" -eq 2 ]
  [[ "$output" == *"no tool recipe named 'pi'"* ]]
}

@test "--default outside the selected harnesses is rejected" {
  seed_fixtures
  init_with "" "--tools go --harness pi --default omp"
  [ "$status" -eq 2 ]
  [[ "$output" == *"--default"* ]]
  [ ! -e "$PROJECT/.agent-sandbox/config.toml" ]
}
