#!/bin/bash
# Transparent shim for pip/pip3. Only records installs made outside an
# active virtualenv ($VIRTUAL_ENV unset) — a project's venv deps belong
# in that project's requirements.txt/pyproject.toml in the repo, not here.
REAL="/usr/bin/$(basename "$0")"
[ -x "$REAL" ] || REAL=/usr/bin/pip3
MANIFEST="/home/dev/.claude/provision/pip-global-packages.txt"

"$REAL" "$@"
status=$?

if [ "$status" -eq 0 ] && [ "$1" = "install" ] && [ -z "$VIRTUAL_ENV" ]; then
  shift
  mkdir -p "$(dirname "$MANIFEST")"
  touch "$MANIFEST"
  for arg in "$@"; do
    case "$arg" in
      -*) continue ;;
    esac
    grep -qxF "$arg" "$MANIFEST" || echo "$arg" >> "$MANIFEST"
  done
fi

exit "$status"
