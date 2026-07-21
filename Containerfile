FROM fedora:44

# The universal base for every generated project image. Per-project runtimes
# (node, python3, go, ...) are NOT here: `agent-sandbox init` asks which ones a
# project wants and emits them into .agent-sandbox/Containerfile. What stays is
# what a recipe needs in order to run at all, plus the tools an agent always has.
RUN dnf install -y \
      git curl ca-certificates gnupg2 \
      ripgrep fd-find jq which \
      tmux \
    && dnf clean all
# Starship prompt (cross-shell, git-aware, fast). Installed as root so it lands
# in /usr/local/bin; config is seeded by the launcher into the persisted home.
RUN curl -fsSL https://starship.rs/install.sh | sh -s -- -y

# Non-root user, matching the convention sbx/omp-sbx use (uid 1000).
# --userns=keep-id (podman) or --user "$(id -u):$(id -g)" (docker) at
# `run` time will map this to your real host uid, so bind mounts have
# correct ownership either way.
RUN useradd -m -u 1000 -s /bin/bash agent

# Harnesses install their package CLIs into ~/.local/bin on first run, so PATH
# must carry it. Nothing else will: the launcher mounts the project's persisted
# home over /home/agent, burying the .bash_profile that would normally add this,
# and a harness runs its bash tool non-login, which would not source it anyway.
ENV PATH=/home/agent/.local/bin:$PATH

# Agent CLIs are not installed here. `agent-sandbox init` generates a
# per-project .agent-sandbox/Containerfile that builds FROM this image and adds
# the harness and tools that project chose.

USER agent
WORKDIR /workspace

# CMD, not ENTRYPOINT: the launcher starts the container with `sleep infinity`
# as its argument and then execs into it. An ENTRYPOINT would prepend bash to
# that argument (`bash sleep infinity`), making bash treat `sleep` as a script
# path to execute rather than a command.
CMD ["/bin/bash"]