FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y \
        openssh-server \
        curl \
        git \
        ca-certificates \
        gnupg \
        sudo \
    && rm -rf /var/lib/apt/lists/*

# Node.js (required by the Claude Code CLI)
RUN curl -fsSL https://deb.nodesource.com/setup_22.x | bash - \
    && apt-get install -y nodejs \
    && rm -rf /var/lib/apt/lists/*

# Tailscale
RUN curl -fsSL https://tailscale.com/install.sh | sh

# Claude Code CLI
RUN npm install -g @anthropic-ai/claude-code

# Transparent package-manager shims: record whatever gets installed at
# runtime (apt-get/apt, `npm install -g`, `pip install` outside a venv)
# into /home/dev/.claude/provision/*.txt, which lives on the persisted
# claude-home volume. entrypoint.sh replays that manifest on every boot,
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
    && chmod 440 /etc/sudoers.d/dev

# Global instructions Claude Code loads at the start of every session,
# regardless of which project directory it's in. Only seeds the volume on
# its first-ever boot (Docker only copies image content into a volume
# mount point when that volume is empty) — a live edit later always wins
# over a rebuilt image, so this is a default, not something re-applied
# on every deploy.
RUN mkdir -p /home/dev/.claude
COPY claude-config/CLAUDE.md /home/dev/.claude/CLAUDE.md

RUN mkdir -p /run/sshd /etc/ssh/host_keys /var/lib/tailscale /var/run/tailscale

COPY sshd_config /etc/ssh/sshd_config
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

EXPOSE 22
ENTRYPOINT ["/entrypoint.sh"]
