#!/usr/bin/env bash
# Fail when mise.toml and mise.lock disagree, or when the lock is not one the agents' toolchain image can use (SF-198).
# agent-image builds /mise from each repo's mise.toml and mise.lock (its toolchains/sanitize.sh) and the agents run with
# MISE_LOCKED=1, so a tool that is not in the lock cannot be installed or resolved. This runs the same lookup:
#   1. every tool in mise.toml, at that version, is in mise.lock (`MISE_LOCKED=1 mise install --dry-run` installs nothing);
#   2. every tool in the lock comes from a backend the image accepts (core, aqua or github: the other backends run a package
#      manager or code at install time, and the image skips the whole repo);
#   3. every tool in the lock has a linux-x64 checksum, except tools of the backends in MISE_LOCK_NO_CHECKSUM (a template's
#      ci.yml sets it when one of its tools downloads and checks itself, so the lock holds no checksum for it).
# Fix a failure with `mise lock` (it writes mise.lock, installs nothing) and commit the result. Renovate runs `mise lock`
# for the tool it bumps, so its pull requests keep the two files in step.
# Usage: check-mise-lock.sh      Run from the repo root, with mise on PATH.
#   MISE_LOCK_NO_CHECKSUM  optional, space-separated backends that need no checksum, e.g. "core:foo core:bar" (default: none).
#   MISE_LOCK_NOT_SERVED   optional, space-separated tool names the agents' image does not serve (agent-image
#                          toolchains/tools.txt), skipped by checks 2 and 3 (default: none).
set -euo pipefail

[ -f mise.lock ] || { echo "mise.lock is missing: run \`mise lock\` and commit it (mise.toml needs lockfile = true)." >&2; exit 1; }
status=0

out=$(mktemp) global=$(mktemp --suffix=.toml)
trap 'rm -f "$out" "$global"' EXIT
# Only this repo's mise.toml counts: not the tools in the developer's own global config or in a parent directory's mise.toml.
if ! MISE_GLOBAL_CONFIG_FILE=$global MISE_CEILING_PATHS=$(dirname "$PWD") MISE_LOCKED=1 mise install --dry-run > "$out" 2>&1; then
  grep -E 'ERROR|not in the lockfile' "$out" >&2 || cat "$out" >&2
  echo "mise.toml and mise.lock disagree: run \`mise lock\` and commit mise.lock." >&2
  status=1
fi

# One line per tool: <name> <backend> <has a linux-x64 checksum: 1|0>.
tools=$(awk '
  /^\[\[tools\./ { if (name != "") print name, backend, sum; name = $0; sub(/^\[\[tools\./, "", name); sub(/\]\]$/, "", name); gsub(/"/, "", name); backend = ""; sum = 0 }
  /^backend = / { backend = $3; gsub(/"/, "", backend) }
  /^\[tools\..*platforms\.linux-x64"\]$/ { in_linux = 1; next }
  /^\[/ { in_linux = 0 }
  in_linux && /^checksum = / { sum = 1 }
  END { if (name != "") print name, backend, sum }
' mise.lock)
while read -r name backend sum; do
  # The image reads only the tools it serves, so a tool it never serves may use any backend.
  [[ " ${MISE_LOCK_NOT_SERVED:-} " != *" $name "* ]] || continue
  case "$backend" in
    core:* | aqua:* | github:*) ;;
    *) echo "$name: backend $backend is not accepted by the agents' toolchain image (core, aqua or github only)." >&2; status=1 ;;
  esac
  if [ "$sum" = 0 ] && [[ " ${MISE_LOCK_NO_CHECKSUM:-} " != *" $backend "* ]]; then
    echo "$name: no linux-x64 checksum in mise.lock (set lockfile_platforms = [\"linux-x64\"] and run \`mise lock\`)." >&2
    status=1
  fi
done <<< "$tools"

[ "$status" = 0 ] && echo "mise.lock matches mise.toml ($(grep -c '^\[\[tools\.' mise.lock) tools)."
exit "$status"
