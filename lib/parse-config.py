#!/usr/bin/env python3
"""Parse .agent-sandbox/config.toml into NUL-delimited key=value records.

Contract:
    argv[1]  path to config.toml
    stdout   NUL-delimited "key=value" records
    exit 0   success
    exit 2   invalid config (message on stderr)
    exit 3   reserved key, not implemented yet (message on stderr)

NUL is the delimiter because TOML strings may contain spaces and newlines, and
NUL is the one framing bash's `read -d ''` cannot misparse.

The config is parsed, never executed: no config file can run host code.
"""

import os
import re
import sys

try:
    import tomllib
except ModuleNotFoundError:  # python3 < 3.11
    print("agent-sandbox: config.toml needs python3 3.11+ (tomllib)", file=sys.stderr)
    sys.exit(2)

EXIT_INVALID = 2
EXIT_UNIMPLEMENTED = 3

TOP_LEVEL_KEYS = {"image", "cmd", "env_file", "network", "resources", "config", "init", "env", "ssh"}

# The split is forced by one existing behaviour: a [[config]] whose `from` is
# missing exits 2 (see config_entries), so a committed host path does not degrade
# for a developer who lacks it — it stops them launching. These are exactly the
# two keys that name a host path, and exactly the two that hard-fail on a clone.
#
# `from` may also be project-relative, which does travel with a clone — but these
# stay local-only anyway, for a second reason the hard-fail argument does not
# cover: a [[config]] entry plants a file at an arbitrary path in the agent's
# home. A shared one would let a cloned repo supply its own models.json and
# point the harness at an endpoint of its choosing, from inside the sandbox.
LOCAL_ONLY = {"env_file", "config", "ssh"}
# [init] is init's record of what this project selected. A local override of it
# would mean nothing.
SHARED_ONLY = {"init"}

# Why each local-only key may not be shared. env_file/config name a host path
# that would not exist on a clone; ssh forwards your agent, a per-developer
# credential decision that must not travel on clone.
LOCAL_ONLY_REASON = {
    "env_file": "names a host path",
    "config": "names a host path",
    "ssh": "forwards your ssh-agent, a per-developer credential choice",
}


def die(msg, code=EXIT_INVALID):
    print(f"agent-sandbox: {msg}", file=sys.stderr)
    sys.exit(code)


def emit(key, value):
    sys.stdout.buffer.write(f"{key}={value}".encode() + b"\0")


def check_keys(table, allowed, where):
    for key in table:
        if key not in allowed:
            die(f"{where}: unknown key {key!r} (allowed: {', '.join(sorted(allowed))})")


def want_str(table, key, where):
    value = table[key]
    if not isinstance(value, str):
        die(f"{where}.{key} must be a string, got {type(value).__name__}")
    return value


def want_str_list(table, key, where):
    value = table[key]
    if not isinstance(value, list) or not all(isinstance(v, str) for v in value):
        die(f"{where}.{key} must be a list of strings")
    return value


def expand(path):
    return os.path.expanduser(os.path.expandvars(path))


def network(table):
    if table is None:
        return
    if not isinstance(table, dict):
        die("[network] must be a table")
    # Reserved for the egress allow-list feature (separate spec). Erroring beats
    # silently ignoring it: a hardening knob that quietly does nothing is worse
    # than one that refuses to start.
    if "allow" in table:
        die(
            "[network] allow is not implemented yet — egress allow-listing is a "
            "separate feature. Remove it to continue.",
            EXIT_UNIMPLEMENTED,
        )
    check_keys(table, {"mode", "ports"}, "[network]")

    if "mode" in table:
        emit("network.mode", want_str(table, "mode", "[network]"))
    if "ports" in table:
        for port in want_str_list(table, "ports", "[network]"):
            emit("network.ports", port)


def resources(table):
    if table is None:
        return
    if not isinstance(table, dict):
        die("[resources] must be a table")
    check_keys(table, {"memory", "cpus", "pids"}, "[resources]")

    if "memory" in table:
        emit("resources.memory", want_str(table, "memory", "[resources]"))
    if "cpus" in table:
        value = table["cpus"]
        # bool is a subclass of int in python; `cpus = true` must not pass.
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            die("[resources].cpus must be a number")
        emit("resources.cpus", value)
    if "pids" in table:
        value = table["pids"]
        if isinstance(value, bool) or not isinstance(value, int):
            die("[resources].pids must be an integer")
        emit("resources.pids", value)


HOME_IN_CONTAINER = "/home/agent"

ENV_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*\Z")
# HOME is set by the launcher; PATH is owned by the image (base + recipe
# runtime_env). Letting [env] clobber either breaks the container's contract, so
# they are refused with a pointer to where they actually belong.
RESERVED_ENV = {"HOME", "PATH"}


def env_table(table):
    if table is None:
        return
    if not isinstance(table, dict):
        die("[env] must be a table")
    for name, value in table.items():
        if not ENV_NAME.match(name):
            die(f"[env]: {name!r} is not a valid environment variable name")
        if name in RESERVED_ENV:
            where = "the launcher" if name == "HOME" else "a recipe's runtime_env"
            die(f"[env]: {name} is owned by {where}, not config — set it there")
        if not isinstance(value, str):
            die(f"[env].{name} must be a string, got {type(value).__name__}")
        emit(f"env.{name}", value)


def ssh_table(table):
    if table is None:
        return
    if not isinstance(table, dict):
        die("[ssh] must be a table")
    check_keys(table, {"forward"}, "[ssh]")
    if "forward" in table:
        value = table["forward"]
        if not isinstance(value, bool):
            die("[ssh].forward must be a boolean")
        # Only true is worth a record: false is indistinguishable from unset, and
        # both mean "off" to the launcher.
        if value:
            emit("ssh.forward", "true")


def config_entries(entries, project_dir):
    if entries is None:
        return
    if not isinstance(entries, list) or not all(isinstance(e, dict) for e in entries):
        die("[[config]] must be an array of tables")

    for index, entry in enumerate(entries):
        where = f"[[config]] #{index}"
        check_keys(entry, {"from", "to", "mode"}, where)
        for required in ("from", "to", "mode"):
            if required not in entry:
                die(f"{where}: missing required key {required!r}")

        mode = want_str(entry, "mode", where)
        if mode not in ("mount", "seed"):
            die(f'{where}: mode must be "mount" or "seed", got {mode!r}')

        source = expand(want_str(entry, "from", where))
        # Relative resolves against the project, exactly as env_file does. It is
        # anchored to the project rather than $PWD so it stays well-defined, and
        # so a config file kept in the repo can be named without hardcoding a
        # checkout path that only exists on one machine.
        if not os.path.isabs(source):
            source = os.path.join(project_dir, source)
        source = os.path.normpath(source)
        # Directories are rejected on purpose: omp/pi/opencode keep config and
        # state in one directory, and sharing the directory would put every
        # sandbox on one SQLite WAL and cross-pollute session history.
        if os.path.isdir(source):
            die(
                f"{where}: from is a directory: {source} — [[config]] entries name "
                "a single file, so the tool's state stays in the sandbox's home"
            )
        # Podman and docker materialise a *directory* for a bind whose source is
        # missing. Without this check a typo'd path hands the tool an empty
        # directory where it wants a file, and the failure surfaces far away.
        if not os.path.isfile(source):
            die(f"{where}: from does not exist: {source}")

        dest = want_str(entry, "to", where)
        if os.path.isabs(dest):
            die(f"{where}: to must be relative to {HOME_IN_CONTAINER}, got absolute {dest!r}")
        normalised = os.path.normpath(dest)
        if normalised == "." or normalised.startswith(".."):
            die(f"{where}: to escapes {HOME_IN_CONTAINER}: {dest!r}")

        emit(f"config.{index}.from", source)
        emit(f"config.{index}.to", normalised)
        emit(f"config.{index}.mode", mode)


def merge(shared, local):
    """Local wins. Tables merge one level deep; scalars and lists replace.

    Tables merge because overriding one knob must not silently drop its
    neighbours: a local [resources] memory must leave the shared cpus alone.
    Lists replace because a half-inherited port list has no legible meaning —
    a developer overriding ports means *these* ports.
    """
    merged = dict(shared)
    for key, value in local.items():
        if isinstance(value, dict) and isinstance(merged.get(key), dict):
            merged[key] = {**merged[key], **value}
        else:
            merged[key] = value
    return merged


def load(path):
    """Absent is empty: either half of the split may be missing."""
    if not os.path.isfile(path):
        return {}
    try:
        with open(path, "rb") as handle:
            return tomllib.load(handle)
    except OSError as exc:
        die(f"cannot read {path}: {exc.strerror}")
    except tomllib.TOMLDecodeError as exc:
        die(f"{path}: invalid TOML: {exc}")


def check_placement(shared, local):
    for key in sorted(LOCAL_ONLY & set(shared)):
        reason = LOCAL_ONLY_REASON.get(key, "is local-only")
        die(
            f"config.toml: {key!r} {reason}, so it cannot be shared — "
            "move it to config.local.toml"
        )
    for key in sorted(SHARED_ONLY & set(local)):
        die(f"config.local.toml: {key!r} is init's record — it belongs in config.toml")
def main():
    if not 2 <= len(sys.argv) <= 3:
        die("usage: parse-config.py <config.toml> [config.local.toml]")

    shared_path = sys.argv[1]
    local_path = sys.argv[2] if len(sys.argv) == 3 else None

    # <project>/.agent-sandbox/config.toml -> <project>. Derived from the shared
    # path as a string, so it is correct even when that file does not exist.
    project_dir = os.path.dirname(os.path.dirname(os.path.abspath(shared_path)))

    shared = load(shared_path)
    local = load(local_path) if local_path else {}

    check_keys(shared, TOP_LEVEL_KEYS, "config.toml")
    check_keys(local, TOP_LEVEL_KEYS, "config.local.toml")
    check_placement(shared, local)

    cfg = merge(shared, local)

    # [init] is deliberately not read here. It is init's own record of what the
    # project selected; the launcher has no use for it. Accepting it in
    # TOP_LEVEL_KEYS and never emitting it is the whole implementation.
    if "image" in cfg:
        emit("image", want_str(cfg, "image", "config.toml"))

    if "cmd" in cfg:
        cmd = want_str_list(cfg, "cmd", "config.toml")
        if not cmd:
            die("cmd must not be empty")
        for arg in cmd:
            emit("cmd", arg)

    if "env_file" in cfg:
        env_file = expand(want_str(cfg, "env_file", "config.toml"))
        if not os.path.isabs(env_file):
            env_file = os.path.join(project_dir, env_file)
        if not os.path.isfile(env_file):
            die(f"env_file does not exist: {env_file}")
        emit("env_file", env_file)

    network(cfg.get("network"))
    resources(cfg.get("resources"))
    env_table(cfg.get("env"))
    ssh_table(cfg.get("ssh"))
    config_entries(cfg.get("config"), project_dir)


if __name__ == "__main__":
    main()