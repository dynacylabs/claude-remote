#!/bin/bash
# Transparent shim for apt-get/apt (invoked as whichever name it's linked
# as). Runs the real binary, then records any packages it installed so
# they can be replayed by entrypoint.sh after a container recreate.
REAL="/usr/bin/$(basename "$0")"
MANIFEST="/home/dev/.claude/provision/apt-packages.txt"

"$REAL" "$@"
status=$?

if [ "$status" -eq 0 ] && [ "$1" = "install" ]; then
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
