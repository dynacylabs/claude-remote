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

2. **Authorize every machine's SSH key** — both laptops, and anything
   else that should be able to connect, such as a jumpbox you run VS
   Code from.

   ```bash
   cp authorized_keys.example authorized_keys
   ```

   On each machine, get the public key:

   ```bash
   cat ~/.ssh/id_ed25519.pub
   ```

   (No key yet? `ssh-keygen -t ed25519 -C "laptop-a"`.) Paste each
   machine's public key into `authorized_keys`, one per line. This is the
   same mechanism for a laptop's terminal SSH session and for a laptop's
   or jumpbox's VS Code Remote-SSH connection (below) — there's no
   separate auth path for VS Code.

3. **Build and start the container.**

   ```bash
   docker compose up -d --build
   ```

   Everything that needs to persist lives under `./data` on the host as
   plain directories (bind mounts, not Docker-managed volumes) — Docker
   creates them automatically on first start. That means you can
   `ls`/`rsync`/back up any of it directly from the server without going
   through SSH into the container. Ownership of `.claude`/`workspace`
   gets fixed to the container's `dev` user automatically on every boot,
   so don't worry about matching UIDs by hand.

4. **Install Tailscale on both laptops** and log into the same tailnet
   (https://tailscale.com/download). Once connected, each laptop can reach
   the container at `dev@<TS_HOSTNAME>` (MagicDNS) — e.g. `dev@claude-remote`.

5. **Log Claude Code into your Max subscription, once, on the container.**

   From either laptop:

   ```bash
   ssh dev@claude-remote
   claude
   ```

   Follow the printed login URL in any browser and complete the OAuth flow.
   Credentials are written to `/home/dev/.claude`, which is bind-mounted
   to `./data/claude-home` on the host — you will not need to log in
   again, from either laptop.

## Day-to-day use

From laptop A (or B):

```bash
ssh dev@claude-remote
cd workspace
git clone git@github.com:you/your-project.git   # first time only — see below for private repos
claude
```

Or point Claude Desktop's SSH remote connection at `dev@claude-remote`
directly instead of using a terminal.

Work normally. When you want to switch laptops, just stop on one and SSH in
from the other — `cd workspace/<project>` and `claude --resume` (or pick the
session from Claude Code's session picker) to pick up the exact same
conversation, since it's reading the same `~/.claude` history on the same
container.

## VS Code Remote-SSH

Either laptop, or a jumpbox, can also open `./data/workspace`'s project
repos directly in VS Code — editing, debugging, and running VS Code's
integrated terminal against the same container everything else here runs
on — using the
[Remote - SSH](https://marketplace.visualstudio.com/items?itemName=ms-vscode-remote.remote-ssh)
extension. This needs nothing container-side beyond what's already
here: the extension connects over plain SSH as `dev`, the same
`authorized_keys` entries that let a laptop SSH in for a terminal
session also let it connect from VS Code, and the extension installs
and runs its own small server process on the container the first time
it connects.

1. **Install the "Remote - SSH" extension** in VS Code, on whichever
   machine (laptop or jumpbox) you're connecting from.

2. **Add an SSH config entry** on that machine (`~/.ssh/config`):

   ```
   Host claude-remote
     HostName <TS_HOSTNAME>
     User dev
   ```

   (Same `<TS_HOSTNAME>` as everywhere else in this README — MagicDNS
   resolves it as long as that machine is on the tailnet.) If that
   machine already SSHes in for terminal use, it very likely already has
   this.

3. **Command Palette → "Remote-SSH: Connect to Host..." → `claude-remote`.**
   VS Code opens a new window connected to the container; use **File →
   Open Folder** to open `/home/dev/workspace/<project>`.

A jumpbox is authorized exactly like a laptop — add its public key to
`authorized_keys` (step 2 above) — there's no separate setup for it.

Running VS Code and a terminal SSH session (or both laptops' VS Code
windows) against the container at the same time is fine — they're
independent processes and don't interfere with each other. The "only one
at a time" caveat above is specifically about sharing one Claude Code
terminal session, not about SSH connections in general.

The server component VS Code installs on first connect is persisted at
`./data/vscode-server` on the host (`/home/dev/.vscode-server` in the
container), so a container recreate doesn't force every client to
re-download it, and any extensions you install *inside* the remote
window (as opposed to on your laptop/jumpbox itself) survive too.

## Outbound SSH (cloning private repos, reaching your other server)

The `authorized_keys` setup above controls who can SSH **into** this
container. That's a different thing from this container needing an
identity of its own to SSH **out** — to clone a private GitHub repo, or
for Claude to `ssh` from inside the container into your other server.

On first boot, `entrypoint.sh` generates a dedicated ed25519 keypair for
the `dev` user at `/home/dev/.ssh/id_ed25519` (persisted at
`./data/dev-ssh` on the host) if one doesn't already exist. `git`/`ssh`
pick it up automatically with no extra config, since it's a default key
filename. The public half is printed once, the moment it's generated:

```bash
docker compose logs claude-remote | grep -A1 "generated a new outbound"
```

or at any time:

```bash
ssh dev@claude-remote cat ~/.ssh/id_ed25519.pub
```

Register that public key wherever this container needs to authenticate as
a client:

- **GitHub** — either add it as a
  [deploy key](https://docs.github.com/en/authentication/connecting-to-github-with-ssh/managing-deploy-keys)
  on one specific private repo (narrowest scope, recommended if this box
  only needs one or two repos), or add it under your own account's
  [SSH keys](https://github.com/settings/keys) if Claude needs to clone
  several of your private repos.
- **Your other server** — append it to that server's
  `~/.ssh/authorized_keys` for whatever account Claude should log in as,
  same as you'd add any other machine's key.

It's a keypair dedicated to this container, not a copy of either laptop's
personal key — so you can revoke just this box's access later without
touching your own.

First connection to a brand-new host (GitHub, or your server) won't hang
on an interactive "are you sure you want to continue connecting?" prompt
— `entrypoint.sh` also writes `~/.ssh/config` with
`StrictHostKeyChecking accept-new`, which trusts a host's key the first
time it's seen (there's no human at the keyboard for Claude to ask) but
still protects against that key changing later.

## Git commit identity

Set `GIT_USER_NAME`/`GIT_USER_EMAIL` in `.env` to control the author on
commits made from this box (Claude's included, since it runs as `dev`
like any other user here). `entrypoint.sh` applies them with
`git config --file ~/.gitconfig user.name/user.email` on every boot —
only those two keys, so any other git config `dev` sets up by hand
(aliases, `core.editor`, etc.) is left alone.

This runs on *every* boot rather than being a one-time seed like
`CLAUDE.md`, because `~/.gitconfig` isn't on a persisted path at all —
editing `.env` and restarting the container is both necessary and
sufficient to change it. If you leave both unset, `git commit` will fail
with git's own "please tell me who you are" error rather than silently
committing as nobody.

## GitHub CLI (gh) authentication

This is a separate credential from the outbound SSH keypair above — that
one covers `git clone`/`git push` (the data plane); `gh` talks to the
GitHub API over HTTPS instead (posting PR comments, `gh pr create`,
checking CI status, etc.), and needs its own token.

Without this set up, `gh` works the first time *someone* happens to run
`gh auth login` interactively inside the container and complete the
browser flow — but that writes to `~/.config/gh`, which isn't on any
persisted path, so the next container recreate silently wipes it. Every
session after that hits the same interactive `gh auth login` prompt
again, with no browser or human at a keyboard on this box to complete
it (see "How this session reaches you" in `CLAUDE.md`) — which is
exactly the inconsistent, stuck-on-login behavior this section fixes.

1. **Create a token** — a
   [personal access token](https://github.com/settings/tokens) (classic
   is simplest; fine-grained works too) with at least `repo` scope (add
   `read:org`/`workflow` if Claude needs to touch those). Treat it like
   any other credential here — scope it narrowly, and prefer one
   dedicated to this box over reusing a token from somewhere else.

2. **Set it in `.env`:**

   ```
   GH_TOKEN=ghp_...
   ```

3. **Restart the container** (`docker compose up -d`). `entrypoint.sh`
   runs `gh auth login --with-token` as `dev` from `GH_TOKEN` on every
   boot — same resilience pattern as the git identity above, re-applied
   each time rather than treated as state to preserve, so editing `.env`
   and restarting is all it takes to set, rotate, or (by clearing the
   variable) stop providing it.

If `GH_TOKEN` is unset, `entrypoint.sh` says so in the logs and leaves
`gh` unauthenticated rather than failing the boot — `gh` commands will
then prompt for `gh auth login` same as before, since there's nothing
for this mechanism to do.

## WebDAV (storage backend for claude-sync)

This box can also act as a self-hosted WebDAV server — a storage backend for
[claude-sync](https://github.com/dynacylabs/claude-sync), which encrypts
(with `age`) and syncs your `~/.claude` state (sessions, history, settings)
somewhere other than this container, e.g. from a laptop that runs Claude
Code locally instead of through `claude-remote`. It's an alternative to
pointing claude-sync at Nextcloud/S3/R2.

It's served by `rclone serve webdav` (bound to loopback only inside the
container) and published over your tailnet by `tailscale serve`, which
terminates HTTPS with a certificate Tailscale provisions automatically —
**not** `tailscale funnel`, so it is never reachable from the public
internet, same boundary as SSH above. claude-sync's WebDAV client refuses
anything that isn't HTTPS unless the host is `localhost`, so this is what
makes it usable at all from another machine.

### One-time setup

1. **Enable Tailscale Serve for your tailnet**, if you haven't already.
   This is an account/tailnet-level toggle, not something this container
   can turn on itself — the first time `entrypoint.sh` runs
   `tailscale serve`, it'll fail with "Serve is not enabled on your
   tailnet" and print a one-time link
   (`https://login.tailscale.com/f/serve?node=...`). Open that link
   (logged in as the tailnet's owner/admin) and follow the prompt, then
   restart the container so `entrypoint.sh` retries. If you'd rather do
   it ahead of time without waiting for that error, the same toggle lives
   under [admin console → DNS](https://login.tailscale.com/admin/dns) →
   "HTTPS Certificates" (Serve's automatic cert provisioning depends on
   this too). Until this is done, claude-sync (or anything else) hitting
   the `https://<TS_HOSTNAME>...ts.net/` URL below will fail — that's the
   likely cause if a client reports something vague about HTTPS/TLS
   rather than a clean connection refused or 401.

2. **Set credentials** in `.env`:

   ```
   WEBDAV_USERNAME=whatever-you-want
   WEBDAV_PASSWORD=a-long-random-password
   ```

   Only HTTP Basic auth is supported (that's all claude-sync's WebDAV
   client sends), so treat this password like any other credential — a
   generated one, not something reused elsewhere. If either variable is
   left unset, `entrypoint.sh` skips starting the WebDAV server entirely
   rather than exposing it without auth.

3. **Restart the container** (`docker compose up -d`) so `entrypoint.sh`
   picks up the new env vars.

### Pointing claude-sync at it

Your tailnet's HTTPS name is `https://<TS_HOSTNAME>.<your-tailnet-name>.ts.net`
(find `<your-tailnet-name>` in `tailscale status` or the admin console).
During `claude-sync init`, choose WebDAV and enter:

- URL: `https://<TS_HOSTNAME>.<your-tailnet-name>.ts.net/`
- Username / password: the `WEBDAV_USERNAME`/`WEBDAV_PASSWORD` you set above
- Path prefix: `claude-sync` (or whatever you prefer — claude-sync creates it)

claude-sync only talks to this over your tailnet, so the machine running it
needs to be logged into the same Tailscale account.

### Persistence

Uploaded data lives at `./data/webdav` on the host, bind-mounted to
`/home/dev/webdav-data` in the container — same bind-mount treatment as
everything else under "What persists" below.

## Installing packages mid-project

The `dev` user has passwordless `sudo`, so Claude can run things like
`sudo apt-get install -y libpq-dev` or `npm install -g <tool>` whenever a
project needs a system dependency, without you having to rebuild the image.

## Nested Docker (Docker-in-Docker)

A full Docker Engine runs *inside* `claude-remote` itself, so Claude can
`docker build`/`docker run`/`docker compose up` for whatever project it's
working on, the same as it would on a normal dev machine — without that
reaching out to, or interfering with, the host's own Docker. `dev` is in
the `docker` group, so no `sudo` is needed for day-to-day use.

This needs `privileged: true` in `docker-compose.yml` (Docker's own
recommendation for Docker-in-Docker) — a real escalation from the
NET_ADMIN/NET_RAW + `/dev/net/tun` it replaces. A privileged container has
full device access and no seccomp/AppArmor confinement, so if something
running inside `claude-remote` (nested containers included) were to break
out, it reaches the *host*, not just this container. That's a materially
bigger blast radius than anything else in this repo. It's an acceptable
tradeoff here for the same reason the passwordless `sudo` above is:
tailnet-only reachability, one trusted user. Reconsider it if either of
those stops being true, or if you'd rather give up true nested isolation
for the lower-privilege alternative — mounting the *host's*
`/var/run/docker.sock` into the container instead, so Claude's containers
run as siblings on the host's own daemon.

Nested images/containers/volumes live in the `claude-remote-docker` named
volume (`/var/lib/docker` in the container) — a named volume rather than
a bind mount for the same reason `claude-remote-agent` below is: the
overlay2 storage driver needs real mount/device support a bind mount
can't always provide. `docker compose down -v` removes it, same caveat as
`claude-remote-agent`.

## What persists, and across what

Everything that matters lives under `./data` on the host as bind
mounts, with one deliberate exception explained below:

- `./data/claude-home` → `/home/dev/.claude` — Claude Code auth + all
  session transcripts, plus the package-install manifest (see below).
  **This is why logins persist** — you never re-run the OAuth flow after
  the first time.
- `./data/workspace` → `/home/dev/workspace` — your actual project repos.
- `./data/webdav` → `/home/dev/webdav-data` — data uploaded via the WebDAV
  server (see "WebDAV (storage backend for claude-sync)" above).
- `./data/dev-ssh` → `/home/dev/.ssh` — inbound `authorized_keys`, plus
  the container's own outbound keypair and `known_hosts` (see
  "Outbound SSH" below).
- `./data/tailscale` → `/var/lib/tailscale` — the container's Tailscale
  identity (stable hostname/IP, no re-authenticating).
- `./data/ssh-host-keys` → `/etc/ssh/host_keys` — SSH host keys (no
  "host identity changed" warning on reconnect).
- `./data/vscode-server` → `/home/dev/.vscode-server` — VS Code
  Remote-SSH's server component and any extensions installed in the
  remote window (see "VS Code Remote-SSH" above).

Two exceptions: `claude-remote-agent` and `claude-remote-docker` are real
**named volumes**, not bind mounts. `claude-remote-agent` is mounted at
`/home/dev/.claude/remote` (nested inside the `claude-home` bind mount
above — Docker handles that fine). Claude
Desktop's remote-session feature deploys its own server binary there and
creates a Unix domain socket under `remote/run/<id>/rpc.sock`. On Docker
Desktop (Mac/Windows), a bind-mounted path is proxied through a
host-filesystem-sharing layer (virtiofs/gRPC-FUSE) that doesn't support
`chmod` on special files like sockets — trying to create that socket
inside a bind mount fails with `chmod socket: ... invalid argument` and
Desktop reports a generic "Couldn't start the remote server". Keeping
these as Docker-managed volumes puts them on storage the Linux VM owns
natively, where sockets (and, for `claude-remote-docker`, overlay2's
mount/device needs) work normally. They still survive recreates like
everything else — they're just not directly `ls`-able from the host the
way the bind-mounted paths are (use `docker compose exec claude-remote ls
~/.claude/remote` instead).

Because the rest are bind mounts rather than named volumes, there's no
`docker compose down -v` footgun for most of this — nothing Docker-managed
to accidentally destroy there. `docker compose down`, `up -d
--force-recreate`, and rebuilding the image all leave `./data` untouched,
since it's just files on the host's own filesystem. **The only way to
lose that part is to delete `./data` yourself** — which also means it's
trivial to back up with `rsync`/`tar`/your normal tools. `docker compose
down -v` *does* remove the `claude-remote-agent` and `claude-remote-docker`
volumes. The former is fine to lose — Desktop just redeploys its
remote-server binary there on the next connection attempt. The latter means
losing every nested image/container/build-cache layer Claude has built up
inside the container — not catastrophic (nothing there is irreplaceable;
it's all rebuildable from each project's own Dockerfile), just slower
until it's rebuilt.

The one implication of switching to bind mounts: Docker's "seed a fresh
volume from whatever the image has at that path" trick no longer
applies, since that's volume-only behavior. The default `CLAUDE.md` (see
below) is seeded explicitly by `entrypoint.sh` instead, precisely to
route around that.

## Automatic package persistence

You don't need to remember to tell Claude to save anything. `apt-get`,
`apt`, `npm`, and `pip`/`pip3` inside the container are transparent
wrapper scripts (`wrappers/*.sh`, installed over the real binaries at
build time) — they run the real command exactly as normal, then quietly
append whatever got installed to a manifest:

- `/home/dev/.claude/provision/apt-packages.txt`
- `/home/dev/.claude/provision/npm-global-packages.txt` (only `-g`/`--global` installs)
- `/home/dev/.claude/provision/pip-global-packages.txt` (only installs outside an active venv)

That directory is under `./data/claude-home` on the host, so the
manifests survive a recreate. `entrypoint.sh` replays them —
`apt-get install`, `npm install -g`, `pip3 install --break-system-packages`
— on every container boot, before `sshd` starts, so a recreated container
ends up with the same system packages it had before, automatically.

This is deliberately scoped to *system-level* installs. A project's own
dependencies (`requirements.txt`, `package.json`, a local venv, local
`node_modules`) are **not** captured here — they already live in the git
repo under `./data/workspace`, and a fresh clone + `npm install`/
`pip install -r requirements.txt` is the normal, correct way to restore
them. Capturing those into a global manifest too would just pollute the
system Python/npm with project-pinned versions across unrelated projects.

Known limitation: only *installs* are tracked, not removals — if you
`apt-get remove` something, it'll come back on the next recreate until
you manually delete its line from the manifest.

## Standing instructions for Claude (per-project isolation)

[`claude-config/CLAUDE.md`](claude-config/CLAUDE.md) is baked into the
image at `/opt/claude-defaults/CLAUDE.md`. On first boot, `entrypoint.sh`
copies it to `/home/dev/.claude/CLAUDE.md` (i.e. `./data/claude-home/CLAUDE.md`
on the host) — Claude Code loads whatever's there automatically at the
start of every session on the box, no matter which project directory
it's in. It tells Claude to isolate each project's own dependencies
inside that project (a Python `.venv`, local `node_modules`, etc.),
gitignored, rather than installing them system-wide — so a project's
deps live in its own repo under `./data/workspace` and need nothing from
the apt/npm/pip provisioning mechanism above to survive a recreate.

`entrypoint.sh` only copies the default in when
`/home/dev/.claude/CLAUDE.md` doesn't already exist, so after the first
boot this file lives purely on the host at `./data/claude-home/CLAUDE.md`
— you (or Claude) can edit it live and that edit sticks; rebuilding the
image with a changed `claude-config/CLAUDE.md` will **not** retroactively
update it. To push a real update, edit
`./data/claude-home/CLAUDE.md` directly on the host (or
`/home/dev/.claude/CLAUDE.md` from inside the container), or delete that
one file to force it to be reseeded from the image on next boot.

## Updating Claude Code

```bash
docker compose exec claude-remote npm update -g @anthropic-ai/claude-code
```

## Notes

- SSH is only reachable over your tailnet — no port is published to the
  host, so there's nothing exposed to the public internet.
- Password and keyboard-interactive auth are disabled; only the keys in
  `authorized_keys` can log in, and only as the unprivileged `dev` user.
