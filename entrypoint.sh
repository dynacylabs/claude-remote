#!/bin/bash
set -e

# --- Persistent SSH host keys (so laptops don't see a "host identity
#     changed" warning every time the container is recreated) ---
for type in rsa ecdsa ed25519; do
  f="/etc/ssh/host_keys/ssh_host_${type}_key"
  if [ ! -f "$f" ]; then
    ssh-keygen -q -N "" -t "$type" -f "$f"
  fi
done

# --- Inbound: authorized_keys (which laptops may SSH into this box).
#     Source file is bind-mounted read-only outside .ssh; copy it in on
#     every boot so edits to it (adding/rotating a laptop's key) take
#     effect, and so we can set the permissions sshd's StrictModes
#     requires, which a read-only mount wouldn't allow in place. ---
mkdir -p /home/dev/.ssh
if [ -f /home/dev/authorized_keys.src ]; then
  cp /home/dev/authorized_keys.src /home/dev/.ssh/authorized_keys
fi

# --- Outbound: a dedicated keypair this container uses as a *client* —
#     to clone private repos from GitHub, or SSH from inside the
#     container out to your other server. Generated once and persisted
#     (./data/dev-ssh on the host), never regenerated after that, since
#     the whole point is for the public half to stay registered wherever
#     you add it. ---
if [ ! -f /home/dev/.ssh/id_ed25519 ]; then
  ssh-keygen -q -N "" -t ed25519 -C "dev@${TS_HOSTNAME:-claude-remote}" -f /home/dev/.ssh/id_ed25519
  echo "[provision] generated a new outbound SSH keypair — add this public key to GitHub / your other hosts:"
  cat /home/dev/.ssh/id_ed25519.pub
fi

# Auto-trust a host's key on first connection instead of hanging on an
# interactive prompt (there's no human at the keyboard when Claude runs
# `git clone`/`ssh` from inside the container) — still protects against a
# host key changing later, unlike disabling checking outright.
if [ ! -f /home/dev/.ssh/config ]; then
  printf 'Host *\n  StrictHostKeyChecking accept-new\n' > /home/dev/.ssh/config
fi

chown -R dev:dev /home/dev/.ssh
chmod 700 /home/dev/.ssh
chmod 600 /home/dev/.ssh/authorized_keys /home/dev/.ssh/id_ed25519 /home/dev/.ssh/config 2>/dev/null || true
chmod 644 /home/dev/.ssh/id_ed25519.pub 2>/dev/null || true

PROVISION_DIR=/home/dev/.claude/provision
mkdir -p "$PROVISION_DIR"

# Seed the default global CLAUDE.md once. /home/dev/.claude is a bind
# mount, so (unlike a named volume) nothing baked into the image ever
# shows up there on its own — do it explicitly, and only if a live copy
# doesn't already exist, so an edit made later is never overwritten.
if [ ! -f /home/dev/.claude/CLAUDE.md ]; then
  cp /opt/claude-defaults/CLAUDE.md /home/dev/.claude/CLAUDE.md
fi

chown -R dev:dev /home/dev/.claude /home/dev/workspace 2>/dev/null || true

# VS Code Remote-SSH's server bits (see docker-compose.yml) — bind-mounted,
# so same as every other bind mount here, fix ownership on every boot
# rather than assuming the host directory was created as dev:dev.
mkdir -p /home/dev/.vscode-server
chown -R dev:dev /home/dev/.vscode-server 2>/dev/null || true

# --- Git identity for commits made from this box (Claude included).
#     ~/.gitconfig isn't under any persisted path, so re-apply it from
#     .env on every boot rather than treating it as state to preserve —
#     that also means editing .env and restarting is all it takes to
#     change it later. Uses `git config --file`, not `git config
#     --global` as dev, so it only ever touches these two keys and
#     leaves any other git config dev sets up (aliases, editor, etc.)
#     alone. ---
if [ -n "${GIT_USER_NAME}" ]; then
  git config --file /home/dev/.gitconfig user.name "${GIT_USER_NAME}"
fi
if [ -n "${GIT_USER_EMAIL}" ]; then
  git config --file /home/dev/.gitconfig user.email "${GIT_USER_EMAIL}"
fi
chown dev:dev /home/dev/.gitconfig 2>/dev/null || true

# --- gh (GitHub CLI) auth. Separate credential from the outbound SSH
#     keypair above — that covers git clone/push, this covers the
#     GitHub API (PR comments, `gh pr create`, etc.). ~/.config/gh isn't
#     on any persisted path, so re-authenticate from GH_TOKEN (in .env)
#     on every boot rather than treating it as state to preserve — same
#     pattern as the git identity above. This is what makes `gh` work
#     consistently no matter which session (SSH, VS Code, Claude Desktop
#     remote) happens to run it first, instead of one session's one-off
#     interactive `gh auth login` working until the next recreate wipes
#     it and leaves every other session stuck on that same prompt. ---
if [ -n "${GH_TOKEN}" ]; then
  echo "${GH_TOKEN}" | su - dev -c "gh auth login --hostname github.com --git-protocol ssh --with-token" \
    || echo "[provision] warning: gh auth login failed — check GH_TOKEN" >&2
else
  echo "[provision] GH_TOKEN not set — gh CLI will prompt for 'gh auth login' instead of working non-interactively"
fi

# --- Replay system packages recorded by the apt/npm/pip wrappers, so
#     anything installed mid-project survives a container recreate. A
#     failure here must not block sshd from starting — that would lock
#     both laptops out of a box they need to fix it from. ---
if [ -s "$PROVISION_DIR/apt-packages.txt" ]; then
  echo "[provision] reinstalling apt packages: $(cat "$PROVISION_DIR/apt-packages.txt" | tr '\n' ' ')"
  apt-get update -qq || echo "[provision] warning: apt-get update failed" >&2
  xargs -a "$PROVISION_DIR/apt-packages.txt" apt-get install -y \
    || echo "[provision] warning: some apt packages failed to reinstall" >&2
fi

if [ -s "$PROVISION_DIR/npm-global-packages.txt" ]; then
  echo "[provision] reinstalling global npm packages: $(cat "$PROVISION_DIR/npm-global-packages.txt" | tr '\n' ' ')"
  xargs -a "$PROVISION_DIR/npm-global-packages.txt" npm install -g \
    || echo "[provision] warning: some npm packages failed to reinstall" >&2
fi

if [ -s "$PROVISION_DIR/pip-global-packages.txt" ]; then
  echo "[provision] reinstalling global pip packages: $(cat "$PROVISION_DIR/pip-global-packages.txt" | tr '\n' ' ')"
  xargs -a "$PROVISION_DIR/pip-global-packages.txt" pip3 install --break-system-packages \
    || echo "[provision] warning: some pip packages failed to reinstall" >&2
fi

# --- Docker (nested docker-in-docker, see docker-compose.yml for the
#     `privileged: true` this needs). /var/lib/docker is a named volume,
#     not a bind mount, for the same reason claude-remote-agent further
#     down in docker-compose.yml is: the overlay2 storage driver needs
#     real mount/device support a host-filesystem-sharing proxy
#     (virtiofs/gRPC-FUSE on Docker Desktop) doesn't provide for a bind
#     mount. A failure here must not block sshd — same resilience
#     pattern as the provisioning replay above. ---
dockerd >/var/log/dockerd.log 2>&1 &

for i in $(seq 1 40); do
  docker info >/dev/null 2>&1 && break
  sleep 0.5
done

if ! docker info >/dev/null 2>&1; then
  echo "[provision] warning: nested dockerd did not come up — see /var/log/dockerd.log" >&2
fi

# --- Tailscale ---
mkdir -p /var/run/tailscale
tailscaled --state=/var/lib/tailscale/tailscaled.state \
           --socket=/var/run/tailscale/tailscaled.sock &

for i in $(seq 1 20); do
  tailscale --socket=/var/run/tailscale/tailscaled.sock status >/dev/null 2>&1 && break
  sleep 0.5
done

if [ -n "${TS_AUTHKEY}" ]; then
  tailscale --socket=/var/run/tailscale/tailscaled.sock up \
    --authkey="${TS_AUTHKEY}" \
    --hostname="${TS_HOSTNAME:-claude-remote}" \
    --ssh=false
else
  tailscale --socket=/var/run/tailscale/tailscaled.sock up \
    --hostname="${TS_HOSTNAME:-claude-remote}" \
    --ssh=false
fi

# --- WebDAV: a storage backend for claude-sync (https://github.com/dynacylabs/claude-sync)
#     to push/pull encrypted ~/.claude state against, as a self-hosted
#     alternative to Nextcloud/S3/R2. `rclone serve webdav` binds to
#     loopback only; `tailscale serve` is what actually exposes it, over
#     the tailnet (not the public internet — that would be `tailscale
#     funnel`, which we deliberately don't use), with Tailscale's own
#     auto-provisioned HTTPS cert. That satisfies claude-sync's client,
#     which refuses a WebDAV URL that isn't HTTPS unless it's localhost. ---
mkdir -p /home/dev/webdav-data
chown dev:dev /home/dev/webdav-data

if [ -n "${WEBDAV_USERNAME}" ] && [ -n "${WEBDAV_PASSWORD}" ]; then
  rclone serve webdav /home/dev/webdav-data \
    --addr 127.0.0.1:8765 \
    --user "${WEBDAV_USERNAME}" \
    --pass "${WEBDAV_PASSWORD}" \
    --log-level NOTICE &

  for i in $(seq 1 20); do
    curl -sf -o /dev/null -u "${WEBDAV_USERNAME}:${WEBDAV_PASSWORD}" http://127.0.0.1:8765/ && break
    sleep 0.5
  done

  # `serve reset` first so this stays idempotent across container
  # restarts instead of erroring/duplicating on a config that's already
  # there from a previous boot.
  tailscale --socket=/var/run/tailscale/tailscaled.sock serve reset >/dev/null 2>&1 || true
  tailscale --socket=/var/run/tailscale/tailscaled.sock serve --bg http://127.0.0.1:8765 \
    || echo "[provision] warning: 'tailscale serve' failed to publish WebDAV — run 'tailscale serve --bg http://127.0.0.1:8765' by hand inside the container to see why (likely: Serve isn't enabled for this tailnet yet, or HTTPS Certificates isn't turned on — both are one-time steps in the admin console, and the command itself will print a setup link the first time)" >&2
else
  echo "[provision] WEBDAV_USERNAME/WEBDAV_PASSWORD not set — skipping WebDAV server (claude-sync backend unavailable)"
fi

exec /usr/sbin/sshd -D -e
