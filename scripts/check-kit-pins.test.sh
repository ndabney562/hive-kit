#!/bin/sh
# Tests check-kit-pins.sh: matching pins pass (exit 0), mismatched pins fail (exit 1), no-pin passes (exit 0).
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/AppA" "$tmp/AppB" "$tmp/AppC"

cat > "$tmp/AppA/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "AppA",
    dependencies: [
        .package(url: "https://github.com/ndabney562/hive-kit", from: "1.37.0"),
    ]
)
EOF

cat > "$tmp/AppB/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "AppB",
    dependencies: [
        .package(url: "https://github.com/ndabney562/hive-kit", from: "1.37.0"),
    ]
)
EOF

cat > "$tmp/AppC/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "AppC",
    dependencies: []
)
EOF

sh "$here/check-kit-pins.sh" "$tmp/AppA/Package.swift" "$tmp/AppB/Package.swift" "$tmp/AppC/Package.swift" >/dev/null
sh "$here/check-kit-pins.sh" "$tmp/AppC/Package.swift" >/dev/null

cat > "$tmp/AppB/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "AppB",
    dependencies: [
        .package(url: "https://github.com/ndabney562/hive-kit", from: "1.36.0"),
    ]
)
EOF

if sh "$here/check-kit-pins.sh" "$tmp/AppA/Package.swift" "$tmp/AppB/Package.swift" >/dev/null 2>&1; then
  echo "FAIL: mismatched pins were not caught"
  exit 1
fi

# Verify no-argument default scan across sibling Hive* directories.
mkdir -p "$tmp/Hive.Kit/scripts" "$tmp/HiveApp1" "$tmp/HiveApp2"
cp "$here/check-kit-pins.sh" "$tmp/Hive.Kit/scripts/"
cp "$tmp/AppA/Package.swift" "$tmp/HiveApp1/Package.swift"
cp "$tmp/AppA/Package.swift" "$tmp/HiveApp2/Package.swift"
sh "$tmp/Hive.Kit/scripts/check-kit-pins.sh" >/dev/null

cp "$tmp/AppB/Package.swift" "$tmp/HiveApp2/Package.swift"
if sh "$tmp/Hive.Kit/scripts/check-kit-pins.sh" >/dev/null 2>&1; then
  echo "FAIL: no-arg default scan did not catch mismatched sibling pins"
  exit 1
fi

echo "check-kit-pins.test.sh: ok"
