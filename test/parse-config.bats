#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  PARSER="$REPO_ROOT/lib/parse-config.py"
  CFG="$BATS_TEST_TMPDIR/config.toml"
}

# Records are NUL-delimited; tr makes them assertable as lines.
# pipefail matters: without it $status is tr's, and a parser crash reads as pass.
parse() {
  run bash -c "set -o pipefail; python3 '$PARSER' '$CFG' | tr '\0' '\n'"
}

@test "empty config emits nothing and succeeds" {
  : >"$CFG"
  parse
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
}

@test "image is emitted" {
  echo 'image = "custom:latest"' >"$CFG"
  parse
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "image=custom:latest" ]
}

@test "cmd emits one record per argument" {
  echo 'cmd = ["pi", "--model", "opus"]' >"$CFG"
  parse
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "cmd=pi" ]
  [ "${lines[1]}" = "cmd=--model" ]
  [ "${lines[2]}" = "cmd=opus" ]
}

@test "empty cmd is rejected" {
  echo 'cmd = []' >"$CFG"
  run python3 "$PARSER" "$CFG"
  [ "$status" -eq 2 ]
  [[ "$output" == *"cmd must not be empty"* ]]
}

@test "cmd must be a list of strings" {
  echo 'cmd = "pi"' >"$CFG"
  run python3 "$PARSER" "$CFG"
  [ "$status" -eq 2 ]
  [[ "$output" == *"must be a list of strings"* ]]
}

@test "unknown top-level key is a hard error" {
  echo 'imagee = "typo"' >"$CFG"
  run python3 "$PARSER" "$CFG"
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown key 'imagee'"* ]]
}

@test "invalid TOML is a hard error" {
  echo 'image = ' >"$CFG"
  run python3 "$PARSER" "$CFG"
  [ "$status" -eq 2 ]
  [[ "$output" == *"invalid TOML"* ]]
}
@test "unreadable config file triggers the OSError branch" {
  echo 'image = "x"' >"$CFG"
  chmod 000 "$CFG"
  run python3 "$PARSER" "$CFG"
  [ "$status" -eq 2 ]
  [[ "$output" == *"cannot read"* ]]
  chmod 644 "$CFG"
}

@test "env_file relative to the project dir is resolved and must exist" {
  mkdir -p "$BATS_TEST_TMPDIR/proj/.agent-sandbox"
  CFG="$BATS_TEST_TMPDIR/proj/.agent-sandbox/config.toml"
  LOCAL="$BATS_TEST_TMPDIR/proj/.agent-sandbox/config.local.toml"
  : >"$CFG"
  echo 'env_file = ".agent-sandbox/env"' >"$LOCAL"
  : >"$BATS_TEST_TMPDIR/proj/.agent-sandbox/env"
  parse_both
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "env_file=$BATS_TEST_TMPDIR/proj/.agent-sandbox/env" ]
}
@test "missing env_file is a hard error" {
  mkdir -p "$BATS_TEST_TMPDIR/proj/.agent-sandbox"
  CFG="$BATS_TEST_TMPDIR/proj/.agent-sandbox/config.toml"
  LOCAL="$BATS_TEST_TMPDIR/proj/.agent-sandbox/config.local.toml"
  : >"$CFG"
  echo 'env_file = ".agent-sandbox/nope"' >"$LOCAL"
  run python3 "$PARSER" "$CFG" "$LOCAL"
  [ "$status" -eq 2 ]
  [[ "$output" == *"env_file does not exist"* ]]
}

@test "records are NUL-delimited, not newline-delimited" {
  echo 'cmd = ["a", "b"]' >"$CFG"
  run bash -c "python3 '$PARSER' '$CFG' | od -c | head -1"
  [[ "$output" == *"\0"* ]]
}
@test "network mode and ports are emitted" {
  cat >"$CFG" <<'EOF'
[network]
mode = "none"
ports = ["127.0.0.1:3000:3000", "8080:80"]
EOF
  parse
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "network.mode=none" ]
  [ "${lines[1]}" = "network.ports=127.0.0.1:3000:3000" ]
  [ "${lines[2]}" = "network.ports=8080:80" ]
}

@test "network allow is reserved and exits 3" {
  cat >"$CFG" <<'EOF'
[network]
allow = ["api.anthropic.com"]
EOF
  run python3 "$PARSER" "$CFG"
  [ "$status" -eq 3 ]
  [[ "$output" == *"not implemented yet"* ]]
}

@test "unknown network key is a hard error" {
  cat >"$CFG" <<'EOF'
[network]
moed = "none"
EOF
  run python3 "$PARSER" "$CFG"
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown key 'moed'"* ]]
}

@test "resources are emitted" {
  cat >"$CFG" <<'EOF'
[resources]
memory = "8g"
cpus = 4
pids = 1024
EOF
  parse
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "resources.memory=8g" ]
  [ "${lines[1]}" = "resources.cpus=4" ]
  [ "${lines[2]}" = "resources.pids=1024" ]
}

@test "fractional cpus are allowed" {
  cat >"$CFG" <<'EOF'
[resources]
cpus = 1.5
EOF
  parse
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "resources.cpus=1.5" ]
}

@test "cpus must be a number" {
  cat >"$CFG" <<'EOF'
[resources]
cpus = "lots"
EOF
  run python3 "$PARSER" "$CFG"
  [ "$status" -eq 2 ]
  [[ "$output" == *"cpus must be a number"* ]]
}

@test "boolean cpus is rejected" {
  cat >"$CFG" <<'EOF'
[resources]
cpus = true
EOF
  run python3 "$PARSER" "$CFG"
  [ "$status" -eq 2 ]
  [[ "$output" == *"cpus must be a number"* ]]
}

@test "pids must be an integer" {
  cat >"$CFG" <<'EOF'
[resources]
pids = 1.5
EOF
  run python3 "$PARSER" "$CFG"
  [ "$status" -eq 2 ]
  [[ "$output" == *"pids must be an integer"* ]]
}

@test "network must be a table" {
  echo 'network = "none"' >"$CFG"
  run python3 "$PARSER" "$CFG"
  [ "$status" -eq 2 ]
  [[ "$output" == *"[network] must be a table"* ]]
}

@test "config entry is emitted with an absolute from and normalised to" {
  : >"$BATS_TEST_TMPDIR/models.yml"
  : >"$CFG"
  cat >"$LOCAL" <<EOF
[[config]]
from = "$BATS_TEST_TMPDIR/models.yml"
to = ".omp/agent/models.yml"
mode = "mount"
EOF
  parse_both
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "config.0.from=$BATS_TEST_TMPDIR/models.yml" ]
  [ "${lines[1]}" = "config.0.to=.omp/agent/models.yml" ]
  [ "${lines[2]}" = "config.0.mode=mount" ]
}
@test "multiple config entries are indexed" {
  : >"$BATS_TEST_TMPDIR/a"
  : >"$BATS_TEST_TMPDIR/b"
  : >"$CFG"
  cat >"$LOCAL" <<EOF
[[config]]
from = "$BATS_TEST_TMPDIR/a"
to = "a"
mode = "mount"

[[config]]
from = "$BATS_TEST_TMPDIR/b"
to = "b"
mode = "seed"
EOF
  parse_both
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "config.0.from=$BATS_TEST_TMPDIR/a" ]
  [ "${lines[3]}" = "config.1.from=$BATS_TEST_TMPDIR/b" ]
  [ "${lines[5]}" = "config.1.mode=seed" ]
}
@test "tilde in from is expanded" {
  : >"$CFG"
  cat >"$LOCAL" <<'EOF'
[[config]]
from = "~/.bashrc"
to = ".bashrc"
mode = "mount"
EOF
  parse_both
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "config.0.from=$HOME/.bashrc" ]
}
# A relative `from` resolves against the project, matching how env_file already
# behaves. It lets a config file kept in the repo be named without hardcoding a
# checkout path that exists on one machine only.

@test "a project-relative from resolves against the project root" {
  local proj="$BATS_TEST_TMPDIR/proj"
  mkdir -p "$proj/.agent-sandbox" "$proj/config/pi"
  echo '{"m":1}' >"$proj/config/pi/models.json"
  echo '{"s":1}' >"$proj/config/pi/settings.json"
  : >"$proj/.agent-sandbox/config.toml"
  cat >"$proj/.agent-sandbox/config.local.toml" <<'EOF'
[[config]]
from = "config/pi/models.json"
to   = ".pi/agent/models.json"
mode = "mount"

[[config]]
from = "config/pi/settings.json"
to   = ".pi/agent/settings.json"
mode = "seed"
EOF
  run bash -c "set -o pipefail; python3 '$PARSER' \
    '$proj/.agent-sandbox/config.toml' '$proj/.agent-sandbox/config.local.toml' | tr '\0' '\n'"
  [ "$status" -eq 0 ]
  [[ "$output" == *"config.0.from=$proj/config/pi/models.json"* ]]
  [[ "$output" == *"config.1.from=$proj/config/pi/settings.json"* ]]
}

@test "a project-relative from that does not exist reports the resolved path" {
  local proj="$BATS_TEST_TMPDIR/proj2"
  mkdir -p "$proj/.agent-sandbox"
  : >"$proj/.agent-sandbox/config.toml"
  cat >"$proj/.agent-sandbox/config.local.toml" <<'EOF'
[[config]]
from = "config/pi/nope.json"
to   = ".pi/agent/models.json"
mode = "mount"
EOF
  run python3 "$PARSER" "$proj/.agent-sandbox/config.toml" "$proj/.agent-sandbox/config.local.toml"
  [ "$status" -eq 2 ]
  [[ "$output" == *"from does not exist: $proj/config/pi/nope.json"* ]]
}

@test "[[config]] stays local-only even when from is project-relative" {
  # Not the hard-fail argument — a project-relative path travels with the clone.
  # A shared [[config]] would let a cloned repo plant its own models.json in the
  # agent's home and choose the endpoint the harness talks to.
  local proj="$BATS_TEST_TMPDIR/proj3"
  mkdir -p "$proj/.agent-sandbox/config"
  echo '{"m":1}' >"$proj/.agent-sandbox/config/models.json"
  cat >"$proj/.agent-sandbox/config.toml" <<'EOF'
[[config]]
from = ".agent-sandbox/config/models.json"
to   = ".pi/agent/models.json"
mode = "mount"
EOF
  run python3 "$PARSER" "$proj/.agent-sandbox/config.toml"
  [ "$status" -eq 2 ]
  [[ "$output" == *"cannot be shared"* ]]
}

@test "missing from is a hard error" {
  : >"$CFG"
  cat >"$LOCAL" <<EOF
[[config]]
from = "$BATS_TEST_TMPDIR/nope.yml"
to = "x"
mode = "mount"
EOF
  run python3 "$PARSER" "$CFG" "$LOCAL"
  [ "$status" -eq 2 ]
  [[ "$output" == *"from does not exist"* ]]
}
@test "a directory as from is rejected" {
  mkdir -p "$BATS_TEST_TMPDIR/adir"
  : >"$CFG"
  cat >"$LOCAL" <<EOF
[[config]]
from = "$BATS_TEST_TMPDIR/adir"
to = "x"
mode = "mount"
EOF
  run python3 "$PARSER" "$CFG" "$LOCAL"
  [ "$status" -eq 2 ]
  [[ "$output" == *"from is a directory"* ]]
}
@test "to may not escape /home/agent" {
  : >"$BATS_TEST_TMPDIR/f"
  : >"$CFG"
  cat >"$LOCAL" <<EOF
[[config]]
from = "$BATS_TEST_TMPDIR/f"
to = "../../etc/passwd"
mode = "mount"
EOF
  run python3 "$PARSER" "$CFG" "$LOCAL"
  [ "$status" -eq 2 ]
  [[ "$output" == *"escapes /home/agent"* ]]
}
@test "absolute to is rejected" {
  : >"$BATS_TEST_TMPDIR/f"
  : >"$CFG"
  cat >"$LOCAL" <<EOF
[[config]]
from = "$BATS_TEST_TMPDIR/f"
to = "/etc/passwd"
mode = "mount"
EOF
  run python3 "$PARSER" "$CFG" "$LOCAL"
  [ "$status" -eq 2 ]
  [[ "$output" == *"must be relative to /home/agent"* ]]
}
@test "mode must be mount or seed" {
  : >"$BATS_TEST_TMPDIR/f"
  : >"$CFG"
  cat >"$LOCAL" <<EOF
[[config]]
from = "$BATS_TEST_TMPDIR/f"
to = "x"
mode = "symlink"
EOF
  run python3 "$PARSER" "$CFG" "$LOCAL"
  [ "$status" -eq 2 ]
  [[ "$output" == *'mode must be "mount" or "seed"'* ]]
}
@test "missing required key is a hard error" {
  : >"$BATS_TEST_TMPDIR/f"
  : >"$CFG"
  cat >"$LOCAL" <<EOF
[[config]]
from = "$BATS_TEST_TMPDIR/f"
to = "x"
EOF
  run python3 "$PARSER" "$CFG" "$LOCAL"
  [ "$status" -eq 2 ]
  [[ "$output" == *"missing required key 'mode'"* ]]
}

LOCAL="$BATS_TEST_TMPDIR/config.local.toml"

# Two-path parse. Same NUL framing and pipefail reasoning as parse().
parse_both() {
  run bash -c "set -o pipefail; python3 '$PARSER' '$CFG' '$LOCAL' | tr '\0' '\n'"
}

@test "a missing local file parses the shared file alone" {
  echo 'image = "shared:latest"' >"$CFG"
  rm -f "$LOCAL"
  parse_both
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "image=shared:latest" ]
}

@test "a missing shared file parses the local file alone" {
  rm -f "$CFG"
  echo 'image = "local:latest"' >"$LOCAL"
  parse_both
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "image=local:latest" ]
}

@test "local scalar beats shared" {
  echo 'image = "shared:latest"' >"$CFG"
  echo 'image = "local:latest"' >"$LOCAL"
  parse_both
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "image=local:latest" ]
}

@test "a local table override keeps the shared table's other keys" {
  cat >"$CFG" <<'EOF'
[resources]
memory = "8g"
cpus = 4
EOF
  cat >"$LOCAL" <<'EOF'
[resources]
memory = "16g"
EOF
  parse_both
  [ "$status" -eq 0 ]
  # memory overridden, cpus survived: overriding one knob must not drop its neighbour.
  [[ "$output" == *"resources.memory=16g"* ]]
  [[ "$output" == *"resources.cpus=4"* ]]
  [[ "$output" != *"resources.memory=8g"* ]]
}

@test "a local list replaces the shared list entirely" {
  cat >"$CFG" <<'EOF'
[network]
ports = ["127.0.0.1:3000:3000", "127.0.0.1:4000:4000"]
EOF
  cat >"$LOCAL" <<'EOF'
[network]
ports = ["127.0.0.1:5000:5000"]
EOF
  parse_both
  [ "$status" -eq 0 ]
  [[ "$output" == *"network.ports=127.0.0.1:5000:5000"* ]]
  [[ "$output" != *"3000"* ]]
  [[ "$output" != *"4000"* ]]
}

@test "one path still works, unchanged" {
  echo 'image = "only:latest"' >"$CFG"
  parse
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "image=only:latest" ]
}

@test "three paths is a usage error" {
  : >"$CFG"
  run python3 "$PARSER" "$CFG" "$LOCAL" extra
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage:"* ]]
}
@test "[init] is accepted in the shared file and emitted to nobody" {
  cat >"$CFG" <<'EOF'
image = "shared:latest"

[init]
tools = ["go", "node"]
harnesses = ["pi"]
default = "pi"
EOF
  parse
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "image=shared:latest" ]
  # The launcher never sees it: no record may mention init.
  [[ "$output" != *"init"* ]]
}

@test "[init] in the local file is rejected" {
  : >"$CFG"
  cat >"$LOCAL" <<'EOF'
[init]
tools = ["go"]
EOF
  run python3 "$PARSER" "$CFG" "$LOCAL"
  [ "$status" -eq 2 ]
  [[ "$output" == *"belongs in config.toml"* ]]
}

@test "env_file in the shared file is rejected and names the fix" {
  cat >"$CFG" <<'EOF'
env_file = ".agent-sandbox/env"
EOF
  run python3 "$PARSER" "$CFG"
  [ "$status" -eq 2 ]
  [[ "$output" == *"host path"* ]]
  [[ "$output" == *"config.local.toml"* ]]
}

@test "[[config]] in the shared file is rejected and names the fix" {
  cat >"$CFG" <<'EOF'
[[config]]
from = "~/.pi/agent/models.json"
to = ".pi/agent/models.json"
mode = "mount"
EOF
  run python3 "$PARSER" "$CFG"
  [ "$status" -eq 2 ]
  [[ "$output" == *"host path"* ]]
  [[ "$output" == *"config.local.toml"* ]]
}

@test "[[config]] in the local file is accepted" {
  local pi_models="$BATS_TEST_TMPDIR/models.json"
  echo '{}' >"$pi_models"
  : >"$CFG"
  cat >"$LOCAL" <<EOF
[[config]]
from = "$pi_models"
to = ".pi/agent/models.json"
mode = "mount"
EOF
  parse_both
  [ "$status" -eq 0 ]
  [[ "$output" == *"config.0.mode=mount"* ]]
}

@test "env_file in the local file is accepted" {
  local envf="$BATS_TEST_TMPDIR/env"
  echo 'FOO=bar' >"$envf"
  : >"$CFG"
  echo "env_file = \"$envf\"" >"$LOCAL"
  parse_both
  [ "$status" -eq 0 ]
  [[ "$output" == *"env_file=$envf"* ]]
}

@test "[env] emits one record per variable" {
  cat >"$CFG" <<'EOF'
[env]
GOPRIVATE = "github.com/acme/*"
CGO_ENABLED = "0"
EOF
  parse
  [ "$status" -eq 0 ]
  [[ "$output" == *"env.GOPRIVATE=github.com/acme/*"* ]]
  [[ "$output" == *"env.CGO_ENABLED=0"* ]]
}

@test "[env] value may contain an equals sign" {
  cat >"$CFG" <<'EOF'
[env]
FOO = "a=b=c"
EOF
  parse
  [ "$status" -eq 0 ]
  [[ "$output" == *"env.FOO=a=b=c"* ]]
}

@test "[env] reserved HOME is rejected" {
  cat >"$CFG" <<'EOF'
[env]
HOME = "/somewhere"
EOF
  run python3 "$PARSER" "$CFG"
  [ "$status" -eq 2 ]
  [[ "$output" == *"HOME"* ]]
}

@test "[env] reserved PATH points the user at runtime_env" {
  cat >"$CFG" <<'EOF'
[env]
PATH = "/evil:/usr/bin"
EOF
  run python3 "$PARSER" "$CFG"
  [ "$status" -eq 2 ]
  [[ "$output" == *"runtime_env"* ]]
}

@test "[env] a non-string value is rejected" {
  cat >"$CFG" <<'EOF'
[env]
GOPRIVATE = 42
EOF
  run python3 "$PARSER" "$CFG"
  [ "$status" -eq 2 ]
  [[ "$output" == *"must be a string"* ]]
}

@test "[env] an invalid variable name is rejected" {
  cat >"$CFG" <<'EOF'
[env]
"bad-name" = "x"
EOF
  run python3 "$PARSER" "$CFG"
  [ "$status" -eq 2 ]
  [[ "$output" == *"not a valid environment variable name"* ]]
}

@test "[env] merges shared and local key by key" {
  cat >"$CFG" <<'EOF'
[env]
GOPRIVATE = "github.com/acme/*"
CGO_ENABLED = "1"
EOF
  cat >"$LOCAL" <<'EOF'
[env]
CGO_ENABLED = "0"
EOF
  parse_both
  [ "$status" -eq 0 ]
  [[ "$output" == *"env.GOPRIVATE=github.com/acme/*"* ]]
  [[ "$output" == *"env.CGO_ENABLED=0"* ]]
  [[ "$output" != *"env.CGO_ENABLED=1"* ]]
}

@test "[ssh] forward emits when true" {
  : >"$CFG"
  cat >"$LOCAL" <<'EOF'
[ssh]
forward = true
EOF
  parse_both
  [ "$status" -eq 0 ]
  [[ "$output" == *"ssh.forward=true"* ]]
}

@test "[ssh] forward = false emits nothing" {
  : >"$CFG"
  cat >"$LOCAL" <<'EOF'
[ssh]
forward = false
EOF
  parse_both
  [ "$status" -eq 0 ]
  [[ "$output" != *"ssh.forward"* ]]
}

@test "[ssh] forward must be a boolean" {
  : >"$CFG"
  cat >"$LOCAL" <<'EOF'
[ssh]
forward = "yes"
EOF
  run python3 "$PARSER" "$CFG" "$LOCAL"
  [ "$status" -eq 2 ]
  [[ "$output" == *"forward must be a boolean"* ]]
}

@test "[ssh] in the shared file is rejected and names the fix" {
  cat >"$CFG" <<'EOF'
[ssh]
forward = true
EOF
  run python3 "$PARSER" "$CFG"
  [ "$status" -eq 2 ]
  [[ "$output" == *"cannot be shared"* ]]
  [[ "$output" == *"config.local.toml"* ]]
}

@test "[ssh] unknown key is rejected" {
  : >"$CFG"
  cat >"$LOCAL" <<'EOF'
[ssh]
forwrd = true
EOF
  run python3 "$PARSER" "$CFG" "$LOCAL"
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown key 'forwrd'"* ]]
}
