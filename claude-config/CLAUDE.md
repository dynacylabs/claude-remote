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
