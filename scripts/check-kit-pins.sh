#!/bin/sh
# Fails when two or more Package.swift files pin different hive-kit versions (Hive build 9, 2026-12-06).
# Usage: check-kit-pins.sh [<Package.swift or dir>...]
# With no arguments, scans sibling ../Hive* directories (skipping build/worktree folders).
set -eu
script_dir="$(cd "$(dirname "$0")" && pwd)"
exec python3 -I - "$script_dir" "$@" <<'PY'
import os
import re
import sys

SKIP_DIRS = {".git", ".build", "build", "DerivedData", "SourcePackages", ".claude", ".swiftpm"}
PKG_RE = re.compile(r'\.package\(([^)]*hive-kit[^)]*)\)', re.DOTALL)
VER_RE = re.compile(r'\b(?:from|exact)\s*:\s*"([^"]+)"')


def find_packages(args):
    if args:
        out = []
        for a in args:
            if os.path.isdir(a):
                for root, dirs, files in os.walk(a):
                    dirs[:] = [d for d in dirs if d not in SKIP_DIRS]
                    if "Package.swift" in files:
                        out.append(os.path.join(root, "Package.swift"))
            elif os.path.isfile(a):
                out.append(a)
        return sorted(set(out))

    here = os.path.abspath(os.path.join(script_dir, ".."))
    parent = os.path.dirname(here)
    out = []
    if not os.path.isdir(parent):
        return out
    for entry in sorted(os.listdir(parent)):
        if not entry.startswith("Hive") or "-" in entry:
            continue
        full = os.path.join(parent, entry)
        if not os.path.isdir(full):
            continue
        for root, dirs, files in os.walk(full):
            dirs[:] = [d for d in dirs if d not in SKIP_DIRS]
            if "Package.swift" in files:
                out.append(os.path.join(root, "Package.swift"))
    return sorted(set(out))


def extract_pin(path):
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        text = f.read()
    for match in PKG_RE.finditer(text):
        ver = VER_RE.search(match.group(1))
        if ver:
            return ver.group(1)
    return None


script_dir = sys.argv[1]
pins = []
for pkg in find_packages(sys.argv[2:]):
    ver = extract_pin(pkg)
    if ver is not None:
        pins.append((pkg, ver))

versions = sorted({v for _, v in pins})
if len(versions) > 1:
    print("check-kit-pins: mismatched hive-kit versions across apps:")
    for pkg, ver in pins:
        print(f"  {ver}  {pkg}")
    sys.exit(1)

if versions:
    print(f"check-kit-pins: ok ({len(pins)} package(s) pinned at {versions[0]})")
else:
    print("check-kit-pins: ok (no hive-kit pins found)")
PY
