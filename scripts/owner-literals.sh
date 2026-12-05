#!/bin/sh
# Fails when shipped Swift code names one person's GitHub owner or Mac paths (Hive build 1, 2026-12-05):
# owner, repos and paths come from HiveConfig/settings, never from a literal. Usage: owner-literals.sh <dir>...
# Default dirs: this repo's Sources. Exit 0 clean, 1 with the hits listed.
set -u
cd "$(dirname "$0")/.." || exit 2
[ $# -eq 0 ] && set -- Sources
pattern='ndabney562|/Users/|~/AI\.Stuff|~/Desktop/AI\.Stuff'
hits=$(grep -rnE "$pattern" --include='*.swift' "$@" 2>/dev/null)
if [ -n "$hits" ]; then
  echo "owner-literals: shipped Swift code names an owner or a Mac path; read it from HiveConfig/settings instead:"
  echo "$hits"
  exit 1
fi
echo "owner-literals: clean ($*)"
