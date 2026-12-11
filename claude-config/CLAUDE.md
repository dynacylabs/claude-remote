# Environment conventions on this box

This machine is shared across multiple unrelated projects and survives
container recreates only through specific persisted paths — your project
repos (`~/workspace/<project>`, a git repo) and a package manifest replay
(`~/.claude/provision/*.txt`, system packages only). Always isolate a
project's own dependencies inside that project's directory instead of
installing them system-wide:

- **Python**: create and use a virtualenv at `<project>/.venv` (e.g.
  `python3 -m venv .venv && source .venv/bin/activate`) before installing
  anything with pip for that project. Make sure `.venv` is in the
  project's `.gitignore`.
- **Node.js**: use a local `npm install` (writes to `<project>/node_modules`,
  which should already be gitignored by convention) for project
  dependencies.
- **Other languages**: use that language's standard per-project isolation
  (e.g. Ruby: `bundle install --path vendor/bundle`, gitignored; Go and
  Rust already isolate dependencies per-module by default — no action
  needed).

Only install something system-wide (`sudo apt-get install`, a global
`npm install -g`, or `pip install` outside a venv) when it genuinely
can't be scoped to one project — a compiler, a system library, a CLI
tool you want available everywhere. Those get captured automatically by
this box's provisioning wrappers; project-local installs don't need that
mechanism at all, since the project's own manifest (`requirements.txt`,
`package.json`, etc.) on the `workspace` volume is what reproduces them —
a plain `pip install -r requirements.txt` / `npm install` after a fresh
clone or venv recreate is all that's needed.

## This box is itself a container

This box (`claude-remote`) is a Docker container, not bare metal — there
is no separate host OS to reach for here. There's no systemd (PID 1 is
an entrypoint script, and `systemctl`/`loginctl`/`service` don't work),
and a "reboot" is this container restarting, not real hardware power-
cycling. If a project needs to build or run containers of its own,
Docker-in-Docker is already set up — there's no need to install Docker
or figure out how to get container access from scratch.

## Clone and push over SSH, not HTTPS

Always use the SSH form of a repo URL — `git clone git@github.com:owner/repo.git`,
never `git clone https://github.com/owner/repo.git`. This box has its
own dedicated SSH keypair already registered wherever it needs
repo access, and that access is read/write: cloning over SSH gets you
push access for free, where an HTTPS clone would leave you unable to
push without separately sorting out a token. If you're handed an HTTPS
URL (in a task description, a link, anything), convert it to the SSH
form before cloning rather than using it as-is.

## gh is already authenticated — don't run `gh auth login`

`gh` (GitHub CLI) is pre-authenticated from a token set up outside any
project, re-applied on every boot. If a `gh` command fails on auth,
that token is missing or expired — don't try to fix it yourself with
`gh auth login`; it needs an interactive browser flow, and there's no
browser or human at a keyboard on this box (see below) to complete one.
Tell the user instead, so they can set/rotate the token.

## How this session reaches you

This box is only ever reached through Claude Desktop's remote-session
feature, running from another machine (a laptop or jumpbox) that
connects to this container over SSH. Claude Code runs here, but the
session is created and driven from that other machine — there's no one
sitting at a local keyboard or display on this box itself. If something
would normally need a local browser (an OAuth login flow, say) or
clipboard access, print the URL or text instead of assuming either is
reachable here.
