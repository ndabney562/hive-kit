#!/bin/sh
# Tests owner-literals.sh: a clean tree passes, each banned literal fails.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/scripts" "$tmp/Sources"
cp "$here/owner-literals.sh" "$tmp/scripts/"
echo 'let repo = config.feedRepoPath' > "$tmp/Sources/Ok.swift"
sh "$tmp/scripts/owner-literals.sh" Sources >/dev/null || { echo "FAIL: clean tree flagged"; exit 1; }
for bad in 'let o = "ndabney562"' 'let p = "/Users/someone/x"' 'let p = "~/AI.Stuff/Apps"' 'let p = "~/Desktop/AI.Stuff"'; do
  echo "$bad" > "$tmp/Sources/Bad.swift"
  if sh "$tmp/scripts/owner-literals.sh" Sources >/dev/null; then echo "FAIL: not caught: $bad"; exit 1; fi
done
echo "owner-literals.test.sh: ok"
