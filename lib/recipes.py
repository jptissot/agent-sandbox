#!/usr/bin/env python3
"""Load and validate agent-sandbox recipes.

A recipe is knowledge, not configuration: it says how to install a harness or a
tool, and (for a harness) where that tool keeps its config on the host. Only
`init` reads recipes. The launcher never does.

Contract:
    --validate           validate every discoverable recipe
    --recipes DIR        use this recipe root *instead of* discovery (repeatable;
                         later roots win). Without it: lib/recipes, then
                         ~/.config/agent-sandbox/recipes.
    exit 0               all valid
    exit 2               invalid (message on stderr)

Recipes are parsed, never executed. The shell in `install` runs only inside an
image build, from a Containerfile the user can read.
"""

import argparse
import os
import pathlib
import sys

try:
    import tomllib
except ModuleNotFoundError:  # python3 < 3.11
    print("agent-sandbox: recipes need python3 3.11+ (tomllib)", file=sys.stderr)
    sys.exit(2)

EXIT_INVALID = 2

KINDS = ("harness", "tool")

# Keys every recipe may carry, plus the two that are kind-specific.
COMMON_KEYS = {
    "name",
    "description",
    "packages",
    "install",
    "user",
    "env",
    "runtime_env",
    "needs",
}
KIND_ONLY = {"cmd": "harness", "config": "harness", "detect": "tool"}
ALL_KEYS = COMMON_KEYS | set(KIND_ONLY)

REQUIRED = ("name", "description")
# init writes recipe["cmd"] into config.toml's cmd for the default harness, so a
# harness without one is not a lax recipe — it is a KeyError waiting for whoever
# selects it. Tools are never asked for a cmd.
REQUIRED_BY_KIND = {"harness": ("cmd",)}


class RecipeError(Exception):
    pass


def recipe_roots(extra: list[str] | None = None) -> list[pathlib.Path]:
    """Discovery: shipped root first, user root second. Later wins.

    `extra` (--recipes) *replaces* discovery rather than extending it: a caller
    naming its roots means exactly those. Additive semantics would have no user
    story — a user's own recipes live in ~/.config/agent-sandbox/recipes and are
    found without a flag — and would leave no way to run against a known set,
    which is the one thing a test needs.
    """
    if extra:
        return [pathlib.Path(path) for path in extra]
    xdg = os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config")
    return [
        pathlib.Path(__file__).resolve().parent / "recipes",
        pathlib.Path(xdg) / "agent-sandbox" / "recipes",
    ]


def _want_str(recipe, key, where):
    value = recipe[key]
    if not isinstance(value, str):
        raise RecipeError(f"{where}: {key} must be a string, got {type(value).__name__}")
    return value


def _want_str_list(recipe, key, where):
    value = recipe[key]
    if not isinstance(value, list) or not all(isinstance(v, str) for v in value):
        raise RecipeError(f"{where}: {key} must be a list of strings")
    return value


def _want_str_table(recipe, key, where):
    value = recipe[key]
    if not isinstance(value, dict) or not all(isinstance(v, str) for v in value.values()):
        raise RecipeError(f"{where}: {key} must be a table of strings")
    return value


def validate(recipe, kind, where, stem):
    if not isinstance(recipe, dict):
        raise RecipeError(f"{where}: must be a table")

    for key in recipe:
        if key not in ALL_KEYS:
            raise RecipeError(
                f"{where}: unknown key {key!r} (allowed: {', '.join(sorted(ALL_KEYS))})"
            )
        wanted = KIND_ONLY.get(key)
        if wanted is not None and wanted != kind:
            raise RecipeError(f"{where}: {key!r} is only valid on a {wanted} recipe")

    for key in REQUIRED + REQUIRED_BY_KIND.get(kind, ()):
        if key not in recipe:
            raise RecipeError(f"{where}: missing required key {key!r}")

    name = _want_str(recipe, "name", where)
    # Names key the override rule and `needs`, so an unambiguous mapping from
    # filename to name is what makes "drop a file in to override" work.
    if name != stem:
        raise RecipeError(f"{where}: name {name!r} does not match filename {stem!r}")
    _want_str(recipe, "description", where)

    if "packages" in recipe:
        _want_str_list(recipe, "packages", where)
    if "install" in recipe:
        _want_str(recipe, "install", where)
    if "needs" in recipe:
        _want_str_list(recipe, "needs", where)
    if "detect" in recipe:
        _want_str_list(recipe, "detect", where)

    if "user" in recipe:
        user = _want_str(recipe, "user", where)
        if user not in ("root", "agent"):
            raise RecipeError(f'{where}: user must be "root" or "agent", got {user!r}')

    if "env" in recipe:
        env = _want_str_table(recipe, "env", where)
        for key, value in env.items():
            # The persisted-home mount hides everything the image puts in
            # /home/agent, so an env that redirects an installer there produces a
            # tool that builds fine and does not exist at run time.
            #
            # This is a guard on *build-time destinations*, which is why
            # runtime_env below is exempt rather than sharing the check.
            if value.startswith("/home/"):
                raise RecipeError(
                    f"{where}: env {key} points under /home ({value}); the persisted-home "
                    "mount hides it at run time. If nothing writes it at build time and it "
                    "only needs to resolve at run time (a cache, say), use runtime_env"
                )

    # Same ENV lines, opposite lifetime: a path nothing installs into at build
    # time, read only once the container is up. /home/agent is then the mounted,
    # writable, persisted home — the right place for a cache, and one of the few
    # writable paths at all under a --read-only root. Hence no /home guard.
    if "runtime_env" in recipe:
        _want_str_table(recipe, "runtime_env", where)

    if "cmd" in recipe:
        cmd = _want_str_list(recipe, "cmd", where)
        if not cmd:
            raise RecipeError(f"{where}: cmd must not be empty")

    if "config" in recipe:
        entries = recipe["config"]
        if not isinstance(entries, list) or not all(isinstance(e, dict) for e in entries):
            raise RecipeError(f"{where}: config must be an array of tables")
        for index, entry in enumerate(entries):
            entry_where = f"{where} [[config]] #{index}"
            for key in ("from", "to", "mode"):
                if key not in entry:
                    raise RecipeError(f"{entry_where}: missing required key {key!r}")
            for key in entry:
                if key not in ("from", "to", "mode"):
                    raise RecipeError(f"{entry_where}: unknown key {key!r}")
            mode = _want_str(entry, "mode", entry_where)
            if mode not in ("mount", "seed"):
                raise RecipeError(f'{entry_where}: mode must be "mount" or "seed", got {mode!r}')
            _want_str(entry, "from", entry_where)
            to = _want_str(entry, "to", entry_where)
            if os.path.isabs(to):
                raise RecipeError(f"{entry_where}: to must be relative to /home/agent, got {to!r}")


def load_all(roots: list[pathlib.Path]) -> dict[str, dict]:
    """Load every recipe under every root. Later roots override earlier ones."""
    recipes = {}
    for root in roots:
        for kind in KINDS:
            directory = root / kind
            if not directory.is_dir():
                continue
            for path in sorted(directory.glob("*.toml")):
                where = str(path)
                try:
                    with open(path, "rb") as handle:
                        recipe = tomllib.load(handle)
                except OSError as exc:
                    raise RecipeError(f"{where}: cannot read: {exc.strerror}")
                except tomllib.TOMLDecodeError as exc:
                    raise RecipeError(f"{where}: invalid TOML: {exc}")
                validate(recipe, kind, where, path.stem)
                recipe["kind"] = kind
                recipe["_path"] = where
                # Same name, same kind = the override rule (a later root wins).
                # Same name, different kind = one of them silently vanishes from
                # init's menu, and `needs`, which refers to recipes by bare name,
                # cannot say which one it meant.
                clash = recipes.get(recipe["name"])
                if clash is not None and clash["kind"] != kind:
                    raise RecipeError(
                        f"{where}: name {recipe['name']!r} is used by both a "
                        f"{clash['kind']} recipe ({clash['_path']}) and a {kind} "
                        "recipe; names must be unique across kinds"
                    )
                recipes[recipe["name"]] = recipe
    return recipes


def resolve_needs(selected, recipes):
    """Recipe dicts in dependency order: a recipe's `needs` come before it.

    `needs` is the design's only implicit step, so init prints what this pulled
    in. Order matters to the caller: the generated Containerfile installs in this
    order, and a dependent whose dependency is not yet installed fails the build.
    """
    ordered = []
    done = set()
    visiting = []

    def visit(name):
        if name in done:
            return
        if name in visiting:
            chain = " -> ".join(visiting + [name])
            raise RecipeError(f"needs cycle: {chain}")
        recipe = recipes.get(name)
        if recipe is None:
            raise RecipeError(f"needs unknown recipe {name!r}")
        visiting.append(name)
        for dep in recipe.get("needs", []):
            visit(dep)
        visiting.pop()
        done.add(name)
        ordered.append(recipe)

    for name in selected:
        if name not in recipes:
            raise RecipeError(f"unknown recipe {name!r}")
        visit(name)
    return ordered


def detect(project_dir, recipes):
    """Tool recipes whose marker files sit at the project root.

    Exact filenames, root only: no globbing and no walk. The rule is deliberately
    dumb so that init can print the marker that caused each pre-selection and the
    user can argue with it.
    """
    root = pathlib.Path(project_dir)
    if not root.is_dir():
        raise RecipeError(f"{project_dir}: not a directory")
    matched = {}
    for name, recipe in sorted(recipes.items()):
        if recipe["kind"] != "tool":
            continue
        for marker in recipe.get("detect", []):
            if (root / marker).is_file():
                matched[name] = marker
                break
    return matched


def main():
    parser = argparse.ArgumentParser(prog="recipes.py")
    parser.add_argument("--validate", action="store_true")
    parser.add_argument("--detect", metavar="DIR")
    parser.add_argument("--resolve", metavar="NAME", action="append", default=[])
    parser.add_argument("--recipes", action="append", default=[])
    args = parser.parse_args()

    try:
        recipes = load_all(recipe_roots(args.recipes))
        if args.resolve:
            for recipe in resolve_needs(args.resolve, recipes):
                print(recipe["name"])
        if args.detect:
            for name, marker in detect(args.detect, recipes).items():
                print(f"{name}\t{marker}")
    except RecipeError as exc:
        print(f"agent-sandbox: {exc}", file=sys.stderr)
        sys.exit(EXIT_INVALID)

    if args.validate:
        print(f"{len(recipes)} recipe(s) valid")


if __name__ == "__main__":
    main()