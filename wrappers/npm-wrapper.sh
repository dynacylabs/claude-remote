#!/bin/bash
# Transparent shim for npm. Only global installs (-g/--global) get
# recorded — local `npm install` in a project belongs to that project's
# package.json, which already lives in the repo, not here.
REAL=/usr/bin/npm
MANIFEST="/home/dev/.claude/provision/npm-global-packages.txt"

"$REAL" "$@"
status=$?

is_install=false
is_global=false
pkgs=()
for arg in "$@"; do
  case "$arg" in
    install|i|add) is_install=true ;;
    -g|--global) is_global=true ;;
    -*) ;;
    *) pkgs+=("$arg") ;;
  esac
done

if [ "$status" -eq 0 ] && [ "$is_install" = true ] && [ "$is_global" = true ] && [ "${#pkgs[@]}" -gt 0 ]; then
  mkdir -p "$(dirname "$MANIFEST")"
  touch "$MANIFEST"
  for pkg in "${pkgs[@]}"; do
    grep -qxF "$pkg" "$MANIFEST" || echo "$pkg" >> "$MANIFEST"
  done
fi

exit "$status"
