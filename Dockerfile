FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y \
        openssh-server \
        openssh-sftp-server \
        curl \
        git \
        ca-certificates \
        gnupg \
        sudo \
        procps \
        unzip \
        less \
        rclone \
    && rm -rf /var/lib/apt/lists/*

# systemctl/loginctl exist on this base image (pulled in as a dependency
# of something else) but are non-functional here — this container's PID 1
# is entrypoint.sh, not systemd, so there's no bus for them to talk to
# (`loginctl enable-linger` fails with "Failed to connect to bus: Host is
# down"). A tool that detects "systemd host" by checking for these
# binaries on PATH, then tries to actually use them, would fail exactly
# that way. Removing them makes PATH detection correctly report "no
# systemd" instead of "systemd, but broken."
RUN rm -f /usr/bin/systemctl /usr/bin/loginctl

# Node.js (required by the Claude Code CLI)
RUN curl -fsSL https://deb.nodesource.com/setup_22.x | bash - \
    && apt-get install -y nodejs \
    && rm -rf /var/lib/apt/lists/*

# Tailscale
RUN curl -fsSL https://tailscale.com/install.sh | sh

# Claude Code CLI
RUN npm install -g @anthropic-ai/claude-code

# Docker Engine, nested inside this container ("Docker-in-Docker") so
# Claude can build/run containers for whatever project it's working on,
# the same way it would on a normal dev machine. Needs `privileged: true`
# in docker-compose.yml — see the comment there for the security tradeoff.
RUN install -m 0755 -d /etc/apt/keyrings \
    && curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc \
    && chmod a+r /etc/apt/keyrings/docker.asc \
    && echo \
      "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
      > /etc/apt/sources.list.d/docker.list \
    && apt-get update \
    && apt-get install -y \
        docker-ce \
        docker-ce-cli \
        containerd.io \
        docker-buildx-plugin \
        docker-compose-plugin \
        iptables \
    && rm -rf /var/lib/apt/lists/*

# GitHub CLI — so Claude can post PR comments / create PRs / etc. against
# the GitHub API. This is a separate credential from the SSH deploy key
# above (which only covers git clone/push): entrypoint.sh authenticates
# it non-interactively from GH_TOKEN on every boot — see the comment
# there and the README's "GitHub CLI (gh) authentication" section.
RUN install -m 0755 -d /etc/apt/keyrings \
    && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo \
      "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages/stable/ $(. /etc/os-release && echo "$VERSION_CODENAME") main" \
      > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update \
    && apt-get install -y gh \
    && rm -rf /var/lib/apt/lists/*

# Transparent package-manager shims: record whatever gets installed at
# runtime (apt-get/apt, `npm install -g`, `pip install` outside a venv)
# into /home/dev/.claude/provision/*.txt, which lives on the bind-mounted
# claude-home directory. entrypoint.sh replays that manifest on every boot,
# so system packages installed mid-project survive a container recreate
# without anyone having to remember to save them anywhere.
COPY wrappers/apt-wrapper.sh /usr/local/bin/apt-get
COPY wrappers/npm-wrapper.sh /usr/local/bin/npm
COPY wrappers/pip-wrapper.sh /usr/local/bin/pip3
RUN chmod +x /usr/local/bin/apt-get /usr/local/bin/npm /usr/local/bin/pip3 \
    && ln -s /usr/local/bin/apt-get /usr/local/bin/apt \
    && ln -s /usr/local/bin/pip3 /usr/local/bin/pip

# Non-root user that both laptops SSH in as and that Claude Code runs under.
# Passwordless sudo so Claude can `apt-get install` / `npm install -g`
# whatever a given project needs. This box is reachable only over your
# tailnet and has exactly one human user, so root-equivalent SSH access is
# an acceptable tradeoff here — reconsider if that stops being true.
RUN useradd -m -s /bin/bash dev \
    && mkdir -p /home/dev/.ssh /home/dev/workspace \
    && chown -R dev:dev /home/dev \
    && echo "dev ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/dev \
    && chmod 440 /etc/sudoers.d/dev \
    && usermod -aG docker dev

# Default global instructions Claude Code loads at the start of every
# session, regardless of which project directory it's in. Kept outside
# /home/dev/.claude (a bind mount, so nothing baked in here would ever
# appear there on its own) — entrypoint.sh copies this in only if
# /home/dev/.claude/CLAUDE.md doesn't already exist, so a live edit
# later always wins over a rebuilt image.
COPY claude-config/CLAUDE.md /opt/claude-defaults/CLAUDE.md

RUN mkdir -p /run/sshd /etc/ssh/host_keys /var/lib/tailscale /var/run/tailscale

COPY sshd_config /etc/ssh/sshd_config
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

EXPOSE 22
ENTRYPOINT ["/entrypoint.sh"]
