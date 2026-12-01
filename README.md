# claude-remote

An always-on Docker container, reachable over Tailscale, that both laptops
SSH into to run Claude Code against the same shared workspace. Because the
Claude Code process and its `~/.claude` state (auth + session history) live
on the container rather than on either laptop, laptop B can resume the exact
session laptop A was running — it's the same files on the same machine, not
a sync between two copies.

Only one laptop should be actively connected/typing at a time — this gives
you clean handoff ("A stops, B picks up"), not simultaneous co-editing of
the same terminal.

## One-time setup (on the server)

1. **Get a Tailscale auth key.** In the
   [Tailscale admin console](https://login.tailscale.com/admin/settings/keys),
   generate a key that is **reusable** and **not ephemeral** (so the
   container keeps a stable identity across restarts).

2. **Configure env vars.**

   ```bash
   cp .env.example .env
   # edit .env: paste TS_AUTHKEY, optionally change TS_HOSTNAME
   ```

3. **Authorize both laptops' SSH keys.**

   ```bash
   cp authorized_keys.example authorized_keys
   ```

   On each laptop, get the public key:

   ```bash
   cat ~/.ssh/id_ed25519.pub
   ```

   (No key yet? `ssh-keygen -t ed25519 -C "laptop-a"`.) Paste both laptops'
   public keys into `authorized_keys`, one per line.

4. **Build and start the container.**

   ```bash
   docker compose up -d --build
   ```

   Project repos live at `./data/workspace` on the host (a bind mount,
   not a Docker-managed volume) — Docker creates it automatically on
   first start. That means you can `ls`/`rsync`/back up your projects
   directly from the server without going through SSH into the
   container. Ownership gets fixed to the container's `dev` user
   automatically on every boot, so don't worry about matching UIDs by
   hand.

5. **Install Tailscale on both laptops** and log into the same tailnet
   (https://tailscale.com/download). Once connected, each laptop can reach
   the container at `dev@<TS_HOSTNAME>` (MagicDNS) — e.g. `dev@claude-remote`.

6. **Log Claude Code into your Max subscription, once, on the container.**

   From either laptop:

   ```bash
   ssh dev@claude-remote
   claude
   ```

   Follow the printed login URL in any browser and complete the OAuth flow.
   Credentials are written to `/home/dev/.claude`, which is a persistent
   volume — you will not need to log in again, from either laptop.

## Day-to-day use

From laptop A (or B):

```bash
ssh dev@claude-remote
cd workspace
git clone <your-project>   # first time only
claude
```

Or point Claude Desktop's SSH remote connection at `dev@claude-remote`
directly instead of using a terminal.

Work normally. When you want to switch laptops, just stop on one and SSH in
from the other — `cd workspace/<project>` and `claude --resume` (or pick the
session from Claude Code's session picker) to pick up the exact same
conversation, since it's reading the same `~/.claude` history on the same
container.

## Installing packages mid-project

The `dev` user has passwordless `sudo`, so Claude can run things like
`sudo apt-get install -y libpq-dev` or `npm install -g <tool>` whenever a
project needs a system dependency, without you having to rebuild the image.

## What persists, and across what

Three named volumes plus one bind mount hold everything that matters, and
**surviving a restart is not the same as surviving a recreate** — know
which one you're doing:

- `docker compose restart`, `docker stop`/`start`, or the host rebooting —
  the *same* container comes back. Everything persists, including any
  one-off `sudo apt-get install` packages, since the container's own
  filesystem layer is untouched.
- `docker compose up -d` after a Dockerfile/compose change, `docker compose
  up -d --force-recreate`, or `docker compose down` + `up` — the container
  is destroyed and rebuilt from the image. Only what lives outside that
  container's own filesystem survives:
  - `claude-home` volume → `/home/dev/.claude` — Claude Code auth + all
    session transcripts. **This is why logins persist** — you never
    re-run the OAuth flow after the first time.
  - `./data/workspace` bind mount → `/home/dev/workspace` — your actual
    project repos, living as plain files at that path on the host.
  - `tailscale-state` volume → the container's Tailscale identity (stable
    hostname/IP, no re-authenticating).
  - `ssh-host-keys` volume → SSH host keys (no "host identity changed"
    warning).

  System packages (`apt-get`/`npm -g`/`pip`) installed ad hoc *also*
  survive a recreate — see below — because they get recorded into a file
  under `claude-home`, not because they're in the container's own
  filesystem layer.

  `docker compose down -v` (or `docker volume rm`) destroys the three
  *named volumes* — that's the one command that loses Claude's login,
  session history, and Tailscale/SSH identity. `./data/workspace` is
  unaffected by it either way, since a bind mount is just a host
  directory; only deleting that directory yourself removes it.

## Automatic package persistence

You don't need to remember to tell Claude to save anything. `apt-get`,
`apt`, `npm`, and `pip`/`pip3` inside the container are transparent
wrapper scripts (`wrappers/*.sh`, installed over the real binaries at
build time) — they run the real command exactly as normal, then quietly
append whatever got installed to a manifest:

- `/home/dev/.claude/provision/apt-packages.txt`
- `/home/dev/.claude/provision/npm-global-packages.txt` (only `-g`/`--global` installs)
- `/home/dev/.claude/provision/pip-global-packages.txt` (only installs outside an active venv)

That directory is on the `claude-home` volume, so the manifests survive a
recreate. `entrypoint.sh` replays them — `apt-get install`,
`npm install -g`, `pip3 install --break-system-packages` — on every
container boot, before `sshd` starts, so a recreated container ends up
with the same system packages it had before, automatically.

This is deliberately scoped to *system-level* installs. A project's own
dependencies (`requirements.txt`, `package.json`, a local venv, local
`node_modules`) are **not** captured here — they already live in the git
repo on the `workspace` volume, and a fresh clone + `npm install`/
`pip install -r requirements.txt` is the normal, correct way to restore
them. Capturing those into a global manifest too would just pollute the
system Python/npm with project-pinned versions across unrelated projects.

Known limitation: only *installs* are tracked, not removals — if you
`apt-get remove` something, it'll come back on the next recreate until
you manually delete its line from the manifest.

## Standing instructions for Claude (per-project isolation)

[`claude-config/CLAUDE.md`](claude-config/CLAUDE.md) is baked into the
image at `/home/dev/.claude/CLAUDE.md` — Claude Code loads this
automatically at the start of every session on the box, no matter which
project directory it's in. It tells Claude to isolate each project's own
dependencies inside that project (a Python `.venv`, local
`node_modules`, etc.), gitignored, rather than installing them
system-wide — so a project's deps live in its own repo on the
`workspace` volume and need nothing from the apt/npm/pip provisioning
mechanism above to survive a recreate.

Docker only seeds a volume from the image the *first* time that volume
is created. So after the first boot, this file lives purely on the
`claude-home` volume — you (or Claude) can edit it live and that edit
sticks; rebuilding the image with a changed `claude-config/CLAUDE.md`
will **not** retroactively update it. To push a real update, edit
`/home/dev/.claude/CLAUDE.md` directly in the running container, or
delete the `claude-home` volume to force a reseed (which also wipes
Claude's login and session history — see the persistence section above).

## Updating Claude Code

```bash
docker compose exec claude-remote npm update -g @anthropic-ai/claude-code
```

## Notes

- SSH is only reachable over your tailnet — no port is published to the
  host, so there's nothing exposed to the public internet.
- Password and keyboard-interactive auth are disabled; only the keys in
  `authorized_keys` can log in, and only as the unprivileged `dev` user.
