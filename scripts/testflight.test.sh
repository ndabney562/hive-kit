#!/bin/sh
# Checks scripts/testflight.sh without Xcode: usage errors, a missing Team ID, the --dry-run commands, the release
# evidence gate, the reminder's evidence line and the Hive feed publish (all tools faked: no network).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
sh "$here/testflight.sh" 2>/dev/null && fail "no arguments should fail" || [ $? -eq 2 ] || fail "usage exit code"
mkdir -p "$t/app/Config"
out=$(sh "$here/testflight.sh" "$t/app" Demo Demo --dry-run 2>&1) && fail "no Team ID should fail" || true
echo "$out" | grep -q "no Team ID" || fail "Team ID message"
echo "DEVELOPMENT_TEAM = ABCDE12345" > "$t/app/Config/Signing.xcconfig"
out=$(sh "$here/testflight.sh" "$t/app" Demo Demo --dry-run 2>&1) && fail "missing ExportOptions should fail" || true
echo "$out" | grep -q "ExportOptions.plist is missing" || fail "ExportOptions message"
cp "$here/ExportOptions.plist" "$t/app/Config/"
out=$(sh "$here/testflight.sh" "$t/app" Demo "Demo App" --dry-run)
echo "$out" | grep -q "xcodebuild archive -project $t/app/Demo.xcodeproj -scheme Demo" || fail "archive command: $out"
echo "$out" | grep -q -- "-exportOptionsPlist $t/app/Config/ExportOptions.plist" || fail "export command"
echo "$out" | grep -q "authenticationKey" && fail "no API key unless set"
printf 'DEVELOPMENT_TEAM = ZZZZZ99999\n' > "$t/other.xcconfig"
HIVE_SIGNING="$t/other.xcconfig" sh "$here/testflight.sh" "$t/app" Demo Demo --dry-run | grep -q -- "-xcconfig $t/other.xcconfig" || fail "HIVE_SIGNING"
HIVE_BUILD=20991231.1 sh "$here/testflight.sh" "$t/app" Demo Demo --dry-run | grep -q "CURRENT_PROJECT_VERSION=20991231.1" || fail "HIVE_BUILD"
printf 'DEVELOPMENT_TEAM = ABCDE12345\nASC_KEY_ID = K1\nASC_ISSUER_ID = I1\n' > "$t/app/Config/Signing.xcconfig"
HOME=$t sh "$here/testflight.sh" "$t/app" Demo Demo --dry-run 2>&1 | grep -q "AuthKey_K1.p8 is missing" || fail "key file check"
# A home folder with a space: the key path must reach xcodebuild as one argument.
mkdir -p "$t/my home/.appstoreconnect/private_keys" && touch "$t/my home/.appstoreconnect/private_keys/AuthKey_K1.p8"
cat > "$t/xcodebuild" <<'X'
#!/bin/sh
while [ $# -gt 0 ]; do [ "$1" = -authenticationKeyPath ] && echo "KEY=[$2]"; shift; done
X
chmod +x "$t/xcodebuild"
# A fake osascript records the reminder instead of making a real one.
cat > "$t/osascript" <<'X'
#!/bin/sh
prev=; last=; for a; do prev=$last; last=$a; done; printf '%s\n%s\n' "$prev" "$last" > "$OSA_LOG"
X
chmod +x "$t/osascript"
# A fake App Store Connect: the app record exists, so the check passes.
printf '{"GET /v1/bundleIds?filter[identifier]=com.x.demo&fields[bundleIds]=identifier": [200, {"data": [{"attributes": {"identifier": "com.x.demo"}}]}], "GET /v1/apps?filter[bundleId]=com.x.demo&fields[apps]=bundleId,name": [200, {"data": [{"id": "A1", "attributes": {"bundleId": "com.x.demo"}}]}], "GET /v1/betaGroups?filter[app]=A1&filter[isInternalGroup]=true&include=betaTesters&fields[betaGroups]=name,betaTesters&limit=50": [200, {"data": [{"id": "G1", "relationships": {"betaTesters": {"data": [{"id": "T1"}]}}}]}]}' > "$t/ready.json"
printf '{"GET /v1/bundleIds?filter[identifier]=com.x.demo&fields[bundleIds]=identifier": [200, {"data": [{"attributes": {"identifier": "com.x.demo"}}]}], "GET /v1/apps?filter[bundleId]=com.x.demo&fields[apps]=bundleId,name": [200, {"data": []}]}' > "$t/norecord.json"
mkdir -p "$t/app/Demo.xcodeproj" && echo 'PRODUCT_BUNDLE_IDENTIFIER = com.x.demo;' > "$t/app/Demo.xcodeproj/project.pbxproj"
export HIVE_ASC_FAKE="$t/ready.json" HIVE_ASC_FAKE_LOG="$t/post.log"
# Fake release evidence (evidence.py has its own tests): one that is ready, one that is missing proof. No feed publish.
printf '#!/bin/sh\necho "$@" > "%s/ev.args"; echo "Ready: 3 tests pass, 2 screens"\n' "$t" > "$t/evidence-ok"
printf '#!/bin/sh\necho "- no screenshots"; echo "Missing: no screenshots"; exit 1\n' > "$t/evidence-missing"
chmod +x "$t/evidence-ok" "$t/evidence-missing"
export HIVE_EVIDENCE_CMD="$t/evidence-ok" HIVE_NO_FEED=1
out=$(HOME="$t/my home" PATH="$t:$PATH" HIVE_ASC_FAKE="$t/norecord.json" HIVE_NO_REMIND=1 sh "$here/testflight.sh" "$t/app" Demo Demo 2>&1) && fail "no app record should stop the upload"
echo "$out" | grep -q "NOT READY Demo" || fail "app record message: $out"
echo "$out" | grep -q "KEY=" && fail "archive must not run without an app record"
HOME="$t/my home" sh "$here/testflight.sh" "$t/app" Demo Demo --dry-run | grep -q "asc_check.py $t/app" || fail "dry run shows the check"
out=$(OSA_LOG="$t/osa.log" HIVE_BUILD=7 HOME="$t/my home" PATH="$t:$PATH" sh "$here/testflight.sh" "$t/app" Demo "Demo App")
echo "$out" | grep -q "KEY=\[$t/my home/.appstoreconnect/private_keys/AuthKey_K1.p8\]" || fail "key path split: $out"
[ -f "$t/osa.log" ] && fail "no Apple Reminders item (reminders live only in HiveMind AI)"
echo "$out" | grep -q "HiveMind AI step (add under Next step in HANDOFF.md, not Apple Reminders): \[Noah, ~2 min\] Update Demo App in TestFlight (build 7). Ready: 3 tests pass, 2 screens" || fail "HiveMind AI step line: $out"
[ "$(cat "$t/ev.args")" = "$t/app --build 7 --app Demo" ] || fail "evidence arguments: $(cat "$t/ev.args")"
# The archive goes through heavy-guard (a fake one records its arguments, then runs the command).
printf '#!/bin/sh\necho "$@" > "$GUARD_LOG"; shift 2; exec "$@"\n' > "$t/guard" && chmod +x "$t/guard"
out=$(GUARD_LOG="$t/guard.log" HEAVY_GUARD_BIN="$t/guard" HIVE_NO_REMIND=1 HOME="$t/my home" PATH="$t:$PATH" sh "$here/testflight.sh" "$t/app" Demo Demo)
grep -q "^testflight-Demo -- xcodebuild archive" "$t/guard.log" || fail "archive not guarded: $(cat "$t/guard.log" 2>/dev/null)"
echo "$out" | grep -q "KEY=\[$t/my home/" || fail "guarded archive lost its arguments: $out"
# The release evidence gate: shown on a dry run, and missing proof stops the upload before the archive.
HIVE_EVIDENCE_CMD= HIVE_BUILD=7 HOME="$t/my home" sh "$here/testflight.sh" "$t/app" Demo Demo --dry-run | grep -q "evidence.py $t/app --build 7 --app Demo" || fail "dry run shows the evidence gate"
out=$(HIVE_EVIDENCE_CMD="$t/evidence-missing" HIVE_NO_REMIND=1 HOME="$t/my home" PATH="$t:$PATH" sh "$here/testflight.sh" "$t/app" Demo Demo 2>&1) && fail "missing evidence should stop the upload"
echo "$out" | grep -q "Missing: no screenshots" || fail "missing list shown: $out"
echo "$out" | grep -q "was not uploaded" || fail "not-uploaded message: $out"
echo "$out" | grep -q "KEY=" && fail "archive must not run without evidence"
# After the upload the release goes to the Hive feed (`releases`) through hivemind (a fake records the call).
mkdir -p "$t/app/release-evidence/8" && printf '{"app": "Demo", "build": "8", "ready": true, "tests": {"passed": 3}, "screenshots": []}' > "$t/app/release-evidence/8/evidence.json"
cat > "$t/hm" <<X
#!/bin/sh
if [ "\$2" = show ]; then  # the current file: another app's newest release
  echo '{"schema": 1, "app": "releases", "summary": {"app": "Other", "build": "5", "at": "2026-11-01T00:00:00Z"}}'; exit 0
fi
echo "\$1 \$2 \$3" > "$t/hm.log"
python3 -c "import json,sys; d=json.load(open(sys.argv[1])); s=d['summary']; assert d['app']=='releases' and s['build']=='8' and [a['app'] for a in s['apps']]==['Demo','Other']" "\$4" || exit 1
X
chmod +x "$t/hm"
out=$(HIVE_FEED_LOCK="$t/feed.lock" HIVE_NO_FEED= HIVE_HIVEMIND="$t/hm" HIVE_BUILD=8 HIVE_NO_REMIND=1 HOME="$t/my home" PATH="$t:$PATH" sh "$here/testflight.sh" "$t/app" Demo Demo)
[ "$(cat "$t/hm.log")" = "feed publish releases" ] || fail "feed publish: $(cat "$t/hm.log" 2>/dev/null)"
echo "$out" | grep -q "Published build 8 to the Hive feed" || fail "feed message: $out"
grep -q '"uploaded_at"' "$t/app/release-evidence/8/evidence.json" || fail "an uploaded build is marked (the next build's baseline)"
[ -d "$t/feed.lock" ] && fail "the feed lock is released after publishing"
# Another upload holds the releases feed: this one doesn't publish and leaves that lock alone.
mkdir "$t/feed.lock" && rm -f "$t/hm.log"
out=$(HIVE_FEED_LOCK="$t/feed.lock" HIVE_FEED_LOCK_TRIES=1 HIVE_NO_FEED= HIVE_HIVEMIND="$t/hm" HIVE_BUILD=8 HIVE_NO_REMIND=1 HOME="$t/my home" PATH="$t:$PATH" sh "$here/testflight.sh" "$t/app" Demo Demo 2>&1)
echo "$out" | grep -q "stayed locked" || fail "locked feed message: $out"
[ -f "$t/hm.log" ] && fail "nothing published while another upload holds the feed"
[ -d "$t/feed.lock" ] || fail "the other upload's lock is left alone"
# Optional REA release-exposure gate between archive and exportArchive.
cat > "$t/xcodebuild" <<'X'
#!/bin/sh
if [ "$1" = archive ]; then
  while [ $# -gt 0 ]; do
    [ "$1" = -archivePath ] && mkdir -p "$2/Products/Applications/Demo.app"
    shift
  done
elif [ "$1" = -exportArchive ]; then
  echo "EXPORT_CALLED"
fi
X
chmod +x "$t/xcodebuild"
printf '#!/bin/sh\necho '\''{"normalized_result":{"summary":{"by_status":{"exposed":0}},"checks":[]}}'\''\n' > "$t/rea-ok"
printf '#!/bin/sh\necho '\''{"normalized_result":{"summary":{"by_status":{"exposed":1}},"checks":[{"id":"text.credential_markers","status":"exposed"}]}}'\''\n' > "$t/rea-bad"
chmod +x "$t/rea-ok" "$t/rea-bad"
out=$(HIVE_REA_BIN="$t/rea-ok" HIVE_NO_FEED=1 HIVE_NO_REMIND=1 HOME="$t/my home" PATH="$t:$PATH" sh "$here/testflight.sh" "$t/app" Demo Demo)
echo "$out" | grep -q "EXPORT_CALLED" || fail "rea-ok should allow exportArchive: $out"
out=$(HIVE_REA_BIN="$t/rea-bad" HIVE_NO_FEED=1 HIVE_NO_REMIND=1 HOME="$t/my home" PATH="$t:$PATH" sh "$here/testflight.sh" "$t/app" Demo Demo 2>&1) && fail "rea-bad should block exportArchive"
echo "$out" | grep -q "EXPORT_CALLED" && fail "rea-bad must stop before exportArchive: $out"
echo "$out" | grep -q "1 exposed check(s)" || fail "rea-bad message missing: $out"
echo "testflight.test.sh: all checks passed"
