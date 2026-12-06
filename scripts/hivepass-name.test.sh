#!/bin/sh
# Build 5b: the old code name must not appear in shipped sources (Noah, 2026-12-06). Names only.
cd "$(dirname "$0")/.." || exit 1
old="Hive""Entitlements"
hits=$(grep -rIil "$old" Sources Tests Package.swift StoreKitHost docs 2>/dev/null; find Sources Tests StoreKitHost -iname "*$old*" 2>/dev/null)
if [ -n "$hits" ]; then echo "FAIL: old name in:"; echo "$hits"; exit 1; fi
echo "ok: no old name in shipped sources"
