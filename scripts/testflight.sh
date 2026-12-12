#!/bin/sh
# Archive a Hive app and upload it to App Store Connect, where it appears under TestFlight. Shared by every Hive app
# (Noah, 2026-11-07: one Hive framework); each app's scripts/testflight.sh is a one-line call to this.
# Usage: testflight.sh <app repo dir> <Xcode project/scheme name> <name shown to you> [--dry-run]
#   (--dry-run prints the two xcodebuild commands and runs nothing)
# Needs the Team ID in <repo>/Config/Signing.xcconfig and <repo>/Config/ExportOptions.plist. Signs in with Xcode's
# Apple ID (Xcode › Settings › Accounts), or with an App Store Connect API key when Signing.xcconfig sets ASC_KEY_ID
# and ASC_ISSUER_ID (key file in ~/.appstoreconnect/private_keys/). HiveTempo saw the key answer "Authentication
# failed" in xcodebuild (2026-11-05), so the Apple ID is the default.
# Optional: <repo>/Config/testflight-note.txt is printed after a successful upload (e.g. a CloudKit reminder).
# After an upload it prints the HiveTempo step to add to the app's HANDOFF.md ("Update <name> in TestFlight"). It never
# makes an Apple Reminders item: reminders live only in HiveTempo (Noah, 2026-11-23; agent rules v27).
set -eu
usage() { echo "usage: testflight.sh <repo dir> <project name> <display name> [--dry-run]" >&2; exit 2; }
[ $# -ge 3 ] || usage
here=$(cd "$1" && pwd)
project=$2
name=$3
dry=0
case "${4:-}" in
  --dry-run) dry=1 ;;
  "") ;;
  *) usage ;;
esac
# HIVE_SIGNING points at another Signing.xcconfig (an app's own tests use a temporary one).
signing=${HIVE_SIGNING:-$here/Config/Signing.xcconfig}
if ! [ -f "$signing" ] || ! grep -Eq '^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=[[:space:]]*[A-Za-z0-9]+' "$signing"; then
  echo "testflight.sh: no Team ID. Copy Config/Signing.xcconfig.example to $signing and put your Team ID after DEVELOPMENT_TEAM =" >&2
  exit 1
fi
if ! [ -f "$here/Config/ExportOptions.plist" ]; then
  echo "testflight.sh: $here/Config/ExportOptions.plist is missing (copy it from hive-kit/scripts/ExportOptions.plist)." >&2
  exit 1
fi
if [ "$dry" -eq 0 ] && pgrep -f "xcodebuild.*$project.xcodeproj.*archive" >/dev/null; then
  echo "testflight.sh: another $name archive is running; wait for it." >&2
  exit 1
fi
setting() { sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\([^[:space:]]*\).*/\1/p" "$signing" | tail -1; }
key_id=$(setting ASC_KEY_ID)
issuer=$(setting ASC_ISSUER_ID)
# The API-key arguments, as positional parameters so a path with spaces stays one argument.
set --
if [ -n "$key_id" ] && [ -n "$issuer" ]; then
  key_file=$HOME/.appstoreconnect/private_keys/AuthKey_$key_id.p8
  if ! [ -f "$key_file" ]; then
    echo "testflight.sh: ASC_KEY_ID is set but $key_file is missing. Download the key from App Store Connect › Users and Access › Integrations." >&2
    exit 1
  fi
  set -- -authenticationKeyPath "$key_file" -authenticationKeyID "$key_id" -authenticationKeyIssuerID "$issuer"
fi
# Stop before a 10-minute archive when Apple has no app for this bundle ID (asc_check.py registers a missing bundle
# ID and prints Noah's steps for the app record). Needs the API key; without one it can't check and says so.
if [ -n "$key_id" ] && [ -n "$issuer" ]; then
  if [ "$dry" -eq 1 ]; then
    echo "python3 -I $(dirname "$0")/asc_check.py $here"
  else
    python3 -I "$(dirname "$0")/asc_check.py" "$here" || exit 1
  fi
else
  echo "testflight.sh: no API key, so the App Store Connect app record isn't checked (run asc_check.py by hand)." >&2
fi
# HIVE_BUILD sets the build number by hand: Apple refuses one lower than the last upload (HiveMind, 2026-11-04).
build=${HIVE_BUILD:-$(date +%Y%m%d.%H%M)}
# Release evidence gate (2026-11-13): evidence.py runs the app's tests (through heavy-guard), takes the UI tests'
# iPhone screenshots and writes release-evidence/<build>/evidence.json. Missing proof stops the upload;
# HIVE_EVIDENCE_OVERRIDE="<reason>" releases anyway and records why. HIVE_EVIDENCE_CMD replaces the command in tests.
evidence_py="$(cd "$(dirname "$0")" && pwd)/evidence.py"
evidence() {  # the script path stays one argument even with spaces in it
  if [ -n "${HIVE_EVIDENCE_CMD:-}" ]; then "$HIVE_EVIDENCE_CMD" "$@"; else python3 -I "$evidence_py" "$@"; fi
}
evidence_line=""
if [ "$dry" -eq 1 ]; then
  echo "${HIVE_EVIDENCE_CMD:-python3 -I $evidence_py} $here --build $build --app $project"
else
  if ! evidence_out=$(evidence "$here" --build "$build" --app "$project"); then
    printf '%s\n' "$evidence_out"
    echo "testflight.sh: release evidence is missing, so $name build $build was not uploaded. Fix it, or set HIVE_EVIDENCE_OVERRIDE=\"<reason>\" to release anyway." >&2
    exit 1
  fi
  printf '%s\n' "$evidence_out"
  evidence_line=$(printf '%s\n' "$evidence_out" | tail -1)
fi
archive="$here/build/$project.xcarchive"
run() {
  if [ "$dry" -eq 1 ]; then printf '%s\n' "$*"; else "$@"; fi
}
# The archive runs through agent-rules heavy-guard on Noah's Mac: one heavy job at a time, after load spikes
# pass (it never skips; exit code unchanged). Without heavy-guard it runs directly. HEAVY_GUARD_BIN overrides.
heavy() {
  g="${HEAVY_GUARD_BIN:-$HOME/agent-rules/scripts/heavy-guard}"
  if [ -x "$g" ]; then "$g" "$@"; else shift 2; "$@"; fi
}
run heavy "testflight-$project" -- xcodebuild archive -project "$here/$project.xcodeproj" -scheme "$project" -destination generic/platform=iOS \
  -archivePath "$archive" -allowProvisioningUpdates "$@" -xcconfig "$signing" CURRENT_PROJECT_VERSION="$build"
if [ "$dry" -eq 0 ] && [ -z "${HIVE_NO_REA:-}" ]; then
  rea_bin=${HIVE_REA_BIN:-$(command -v rea || true)}
  app_bundle=""
  for candidate in "$archive/Products/Applications/"*.app; do
    [ -d "$candidate" ] && { app_bundle=$candidate; break; }
  done
  if [ -n "$rea_bin" ] && [ -x "$rea_bin" ] && [ -n "$app_bundle" ]; then
    if ! rea_json=$(cd "$HOME" && "$rea_bin" audit-release-exposure "$app_bundle" --json); then
      echo "testflight.sh: REA release-exposure audit failed for $app_bundle" >&2
      [ -n "${HIVE_EVIDENCE_OVERRIDE:-}" ] || exit 1
    else
      rea_exposed=$(printf '%s' "$rea_json" | python3 -I -c '
import json, sys
d = json.load(sys.stdin)
res = d.get("normalized_result") or {}
exposed = ((res.get("summary") or {}).get("by_status") or {}).get("exposed")
if not isinstance(exposed, int):
    sys.exit(2)
hits = [c.get("id", "") for c in (res.get("checks") or []) if isinstance(c, dict) and c.get("status") == "exposed"]
print(str(exposed) + ":" + ",".join(hits))
' 2>/dev/null) || {
        echo "testflight.sh: invalid JSON from REA release-exposure audit for $app_bundle" >&2
        [ -n "${HIVE_EVIDENCE_OVERRIDE:-}" ] || exit 1
        rea_exposed="0:"
      }
      exposed_count=${rea_exposed%%:*}
      exposed_ids=${rea_exposed#*:}
      if [ "$exposed_count" -gt 0 ]; then
        if [ -n "${HIVE_EVIDENCE_OVERRIDE:-}" ]; then
          echo "testflight.sh: WARNING: REA found $exposed_count exposed check(s) ($exposed_ids); continuing due to HIVE_EVIDENCE_OVERRIDE." >&2
        else
          echo "testflight.sh: REA release-exposure audit found $exposed_count exposed check(s) in $app_bundle ($exposed_ids). Fix before uploading, or set HIVE_EVIDENCE_OVERRIDE=\"<reason>\"." >&2
          exit 1
        fi
      fi
    fi
  fi
fi
run xcodebuild -exportArchive -archivePath "$archive" -exportPath "$here/build/export" \
  -exportOptionsPlist "$here/Config/ExportOptions.plist" -allowProvisioningUpdates "$@"
if [ "$dry" -eq 0 ]; then
  echo "Uploaded $name build $build. $evidence_line"
  # Publish the release to the Hive feed (`releases`) when hivemind is here; HIVE_HIVEMIND overrides, HIVE_NO_FEED=1 skips.
  hm=${HIVE_HIVEMIND:-$(command -v hivemind || true)}
  [ -z "$hm" ] && [ -x "$HOME/AI.Stuff/Apps/HiveMind/hivemind" ] && hm=$HOME/AI.Stuff/Apps/HiveMind/hivemind
  ev_json="$here/release-evidence/$build/evidence.json"
  # Only an uploaded build may be the next one's baseline (evidence.py previous_release).
  [ -f "$ev_json" ] && { python3 -I "$evidence_py" --uploaded "$ev_json" || echo "testflight.sh: couldn't mark build $build uploaded in $ev_json." >&2; }
  if [ -z "${HIVE_NO_FEED:-}" ] && [ -n "$hm" ] && [ -f "$ev_json" ]; then
    # One app at a time reads, merges and publishes `releases`, so two uploads can't drop each other's entry.
    lock=${HIVE_FEED_LOCK:-$HOME/.hive-releases-feed.lock}
    tries=0; locked=0
    until mkdir "$lock" 2>/dev/null && locked=1; do
      tries=$((tries + 1))
      # A lock left by a killed run (older than 10 minutes) is taken over.
      if [ -n "$(find "$lock" -maxdepth 0 -mmin +10 2>/dev/null)" ]; then rmdir "$lock" 2>/dev/null; continue; fi
      [ "$tries" -ge "${HIVE_FEED_LOCK_TRIES:-90}" ] && break
      sleep 2
    done
  fi
  if [ "${locked:-0}" -eq 0 ] && [ -n "${lock:-}" ]; then
    echo "testflight.sh: the releases feed stayed locked for 3 minutes; build $build not published to it (the upload is fine)." >&2
  elif [ "${locked:-0}" -eq 1 ]; then
    feed=$(mktemp); prev=$(mktemp)
    # The current file keeps every other app's newest release (Release 14); without it this release stands alone.
    if "$hm" feed show releases --json > "$prev" 2>/dev/null; then set -- --previous "$prev"; else set --; fi
    if python3 -I "$evidence_py" --feed "$ev_json" "$@" > "$feed" && "$hm" feed publish releases "$feed" >/dev/null 2>&1; then
      echo "Published build $build to the Hive feed (releases)."
    else
      echo "testflight.sh: couldn't publish build $build to the Hive feed (releases); the upload itself is fine." >&2
    fi
    rm -f "$feed" "$prev"
    rmdir "$lock" 2>/dev/null || true
  fi
  [ -f "$ev_json" ] && echo "Commit release-evidence/$build/evidence.json (and its .gitignore) with the HANDOFF update."
  echo "Apple processes it in about 15 minutes; then it appears in App Store Connect › $name › TestFlight and in the TestFlight app on your iPhone."
  if [ -f "$here/Config/testflight-note.txt" ]; then cat "$here/Config/testflight-note.txt"; fi
  echo "HiveMind AI step (add under Next step in HANDOFF.md, not Apple Reminders): [Noah, ~2 min] Update $name in TestFlight (build $build). $evidence_line"
fi
