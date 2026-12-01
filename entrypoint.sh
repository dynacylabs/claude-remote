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

# --- authorized_keys (source file is bind-mounted read-only; copy it
#     in so we can set the ownership/permissions sshd's StrictModes
#     requires, which a read-only mount wouldn't allow in place) ---
mkdir -p /home/dev/.ssh
if [ -f /home/dev/.ssh/authorized_keys.src ]; then
  cp /home/dev/.ssh/authorized_keys.src /home/dev/.ssh/authorized_keys
fi
chown -R dev:dev /home/dev/.ssh
chmod 700 /home/dev/.ssh
chmod 600 /home/dev/.ssh/authorized_keys 2>/dev/null || true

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

exec /usr/sbin/sshd -D -e
