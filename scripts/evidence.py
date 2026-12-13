#!/usr/bin/env python3
"""Release evidence pack for a Hive app: proof that the build going to TestFlight was tested.

Usage: python3 -I evidence.py <app repo> [--build N] [--app NAME]
       python3 -I evidence.py --feed <evidence.json> [--previous <releases feed.json>]   (prints the Hive feed file
       `releases`: this release, plus the newest release of every other app from --previous)
testflight.sh runs it before archiving and uploads only when it exits 0. No network or API calls.

1. Clean tree: refuses when the repo has uncommitted changes (release-evidence/ itself excepted).
2. Tests: runs the PROJECT.md test command, plus the PROJECT.md xcodebuild UI test when that line names one, through
   ~/agent-rules/scripts/heavy-guard <app>-tests (HEAVY_GUARD_BIN overrides) when it exists. Records exit code,
   pass/fail/skip counts (swift test, XCTest, unittest summaries, and the run's .xcresult), duration, commit, and
   whether heavy-guard said "ran under load". Tests run with --retry-quiet: a run that failed while the Mac
   was busy reruns once on a quiet Mac, and only that rerun's output and .xcresult bundles count
   ("quiet_rerun": true).
3. Screenshots: the iPhone image attachments of the newest .xcresult this run made (xcrun xcresulttool), named like
   Bay Ridge's harness shots (path relative to the run folder, compared by bytes/sha256).
4. Build: MARKETING_VERSION and CURRENT_PROJECT_VERSION from the Xcode project (--build wins).
5. Changes (Hive build order #28, Release 14): `baseline` is the newest earlier build in release-evidence/, and
   `changes` lists the commits since its commit (PR titles, first parent only), each marked `phone` when it touches
   app code or resources (not tests, docs or release evidence): those are what to check on the phone.
6. Output: <repo>/release-evidence/<build>/evidence.json (committed) plus the screenshots and index.html, which the
   folder's own .gitignore keeps out of git.
7. Gate: anything missing -> exit 1 and the last line is `Missing: a; b`. HIVE_EVIDENCE_OVERRIDE="<reason>" lets it
   through: the reason goes into evidence.json and a line into HANDOFF.md. Otherwise the last line is
   `Ready: N tests pass, M screens` (or `Override: <reason>`), which testflight.sh puts on Noah's reminder.
Exit: 0 ready or overridden · 1 missing proof · 2 usage. Python 3.9 compatible (system python3).
"""

import argparse
import datetime as dt
import hashlib
import html
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HOME = Path.home()
SCHEMA = 1


def git(repo, *args):
    return subprocess.run(["git", "-C", str(repo), *args], capture_output=True, text=True).stdout


def dirty_files(repo):
    out = git(repo, "status", "--porcelain", "--untracked-files=all")
    return [line[3:] for line in out.splitlines() if line[3:] and not line[3:].startswith("release-evidence/")]


def missing_privacy_manifests(repo, app):
    """App and widget extension directories must carry a valid PrivacyInfo.xcprivacy manifest."""
    issues = []
    targets = []
    app_dir = repo / app
    if app_dir.is_dir():
        targets.append(app_dir)
    for p in sorted(repo.iterdir()):
        if not p.is_dir() or p == app_dir:
            continue
        if p.name.endswith(("Widget", "Extension")) and not p.name.startswith("."):
            targets.append(p)
    for target in targets:
        manifest = target / "PrivacyInfo.xcprivacy"
        if not manifest.is_file():
            issues.append(f"missing PrivacyInfo.xcprivacy in {target.name}")
            continue
        try:
            data = plistlib.loads(manifest.read_bytes())
        except Exception:
            issues.append(f"invalid PrivacyInfo.xcprivacy in {target.name}")
            continue
        if not isinstance(data, dict):
            issues.append(f"invalid PrivacyInfo.xcprivacy in {target.name}")
    return issues


def test_commands(line):
    """The PROJECT.md test command (first `span`), plus any later span that runs xcodebuild tests (UI smoke)."""
    spans = re.findall(r"`([^`]+)`", line)
    if not spans:
        return []
    cmds = [spans[0]]
    cmds += [s for s in spans[1:] if "xcodebuild" in s and re.search(r"\btest\b", s)]
    return cmds


def project_test_line(repo):
    try:
        for line in Path(repo, "PROJECT.md").read_text().splitlines():
            if "**Test command:**" in line:
                return line
    except OSError:
        pass
    return ""


def without_xcodebuild(text):
    """The output minus each xcodebuild run ("Command line invocation:" ... "** TEST/BUILD ... **"): those
    tests are counted from the run's .xcresult instead, so they are never counted twice."""
    keep, inside = [], False
    for line in text.splitlines():
        if line.startswith("Command line invocation:"):
            inside = True
        if not inside:
            keep.append(line)
        if inside and re.match(r"\*\* (TEST|BUILD|TEST BUILD)[A-Z ]* (SUCCEEDED|FAILED|INTERRUPTED) \*\*", line.strip()):
            inside = False
    return "\n".join(keep)


def parse_counts(text):
    """Pass/fail/skip totals from swift test (XCTest and swift-testing) and python unittest output."""
    passed = failed = skipped = 0
    found = False
    lines = text.splitlines()
    for i, line in enumerate(lines):
        # XCTest: the line after "Test Suite 'All tests'|'Selected tests' passed/failed" holds the totals.
        if re.search(r"Test Suite '(All tests|Selected tests)' (passed|failed)", line) and i + 1 < len(lines):
            m = re.search(r"Executed (\d+) tests?, with (?:(\d+) tests? skipped and )?(\d+) failures?", lines[i + 1])
            if m:
                n, s, f = int(m.group(1)), int(m.group(2) or 0), int(m.group(3))
                passed += n - s - f
                skipped += s
                failed += f
                found = True
        m = re.search(r"Test run with (\d+) tests?.* (passed|failed) after", line)  # swift-testing
        if m:
            n = int(m.group(1))
            if m.group(2) == "passed":
                passed += n
            else:
                issues = re.search(r"with (\d+) issues?", line)
                bad = min(n, int(issues.group(1))) if issues else n
                failed += bad
                passed += n - bad
            found = True
        m = re.match(r"Ran (\d+) tests? in", line)  # python unittest
        if m:
            n = int(m.group(1))
            verdict = next((l for l in lines[i + 1:i + 4] if l.startswith(("OK", "FAILED"))), "")
            s = sum(int(x) for x in re.findall(r"skipped=(\d+)", verdict))
            f = sum(int(x) for x in re.findall(r"(?:failures|errors)=(\d+)", verdict))
            passed += n - s - f
            skipped += s
            failed += f
            found = True
    return {"passed": passed, "failed": failed, "skipped": skipped, "found": found}


def derived_data():
    return Path(os.environ.get("HIVE_EVIDENCE_DERIVED_DATA", HOME / "Library" / "Developer" / "Xcode" / "DerivedData"))


def new_xcresults(since, app):
    """This app's .xcresult bundles made at or after `since` (epoch seconds), newest first. Only the app's own
    DerivedData folder (<app>-<hash>) and test bundles (Test-<app>-...), so another app's run never counts."""
    found = []
    for p in derived_data().glob(f"{app}-*/Logs/Test/Test-{app}-*.xcresult"):
        try:
            if p.stat().st_mtime >= since - 1:
                found.append(p)
        except OSError:
            pass
    return sorted(found, key=lambda p: p.stat().st_mtime, reverse=True)


def xcresult_counts(bundle):
    out = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(bundle)],
                         capture_output=True, text=True)
    try:
        d = json.loads(out.stdout)
    except ValueError:
        return None
    return {"passed": int(d.get("passedTests", 0)) + int(d.get("expectedFailures", 0)),
            "failed": int(d.get("failedTests", 0)), "skipped": int(d.get("skippedTests", 0)), "found": True}


def screen_name(suggested):
    """'walk-largest-card_0_EA6A...png' -> 'walk-largest-card.png' (XCTAttachment adds _<n>_<UUID>)."""
    return re.sub(r"_\d+_[0-9A-Fa-f-]{8,}(\.\w+)$", r"\1", suggested)


def export_screens(bundle, out_dir, taken=()):
    """Copy the iPhone image attachments into out_dir. Returns [{path, sha256, appearance, test}]."""
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path", str(bundle),
                        "--output-path", tmp], capture_output=True, text=True)
        try:
            manifest = json.loads(Path(tmp, "manifest.json").read_text())
        except (OSError, ValueError):
            return []
        shots, used = [], set(taken)
        for test in manifest:
            for a in test.get("attachments", []):
                name = a.get("suggestedHumanReadableName") or a.get("exportedFileName", "")
                src = Path(tmp, a.get("exportedFileName", ""))
                if not name.lower().endswith((".png", ".jpg", ".jpeg")) or not src.is_file():
                    continue
                if not str(a.get("deviceName", "")).startswith("iPhone"):
                    continue
                dest = screen_name(name)
                stem, n = dest, 2
                while dest in used:
                    dest = re.sub(r"(\.\w+)$", f"-{n}\\1", stem)
                    n += 1
                used.add(dest)
                shutil.copyfile(src, out_dir / dest)
                low = dest.lower()
                appearance = "dark" if "dark" in low else "light" if "light" in low else "unknown"
                shots.append({"path": dest, "sha256": hashlib.sha256((out_dir / dest).read_bytes()).hexdigest(),
                              "appearance": appearance, "test": test.get("testIdentifier")})
        return sorted(shots, key=lambda s: s["path"])


def build_settings(repo, app):
    """(marketing version, build number) from the app's Xcode project, or (None, None)."""
    projects = sorted(Path(repo).glob(f"{app}.xcodeproj/project.pbxproj")) or \
        sorted(p for p in Path(repo).glob("**/*.xcodeproj/project.pbxproj")
               if not any(x in p.parts for x in (".build", "build", "DerivedData")))
    for pbx in projects:
        text = pbx.read_text(errors="replace")
        ver = re.findall(r"MARKETING_VERSION = ([^;]+);", text)
        build = re.findall(r"CURRENT_PROJECT_VERSION = ([^;]+);", text)
        return (ver[-1].strip().strip('"') if ver else None, build[-1].strip().strip('"') if build else None)
    return None, None


RERUN_MARK = "heavy-guard: failed under load (exit "


def run_tests(repo, app, cmds):
    """Runs the commands (through heavy-guard when present).

    Returns (exit code, output, seconds, under_load, rerun_at, before_rerun). After heavy-guard's quiet rerun,
    output is the rerun's only, rerun_at its start time and before_rerun the .xcresult bundles the failed try
    left (else None and an empty set)."""
    script = " && ".join(f"( {c} )" for c in cmds)
    shell = shutil.which("zsh") or "sh"
    cmd = [shell, "-c", script]
    guard = os.environ.get("HEAVY_GUARD_BIN", str(HOME / "agent-rules" / "scripts" / "heavy-guard"))
    if os.access(guard, os.X_OK):
        cmd = [guard, "--retry-quiet", f"{app}-tests", "--"] + cmd
    start = time.time()
    # Release evidence needs every test and its screenshots, so heavy-guard may never skip a run here as "unchanged"
    # (build 20261213.1021 had no UI screenshots because of that skip).
    # It is also a simulator run, so it never starts beside another heavy job (docs/heavy-work.md: --exclusive).
    env = {**os.environ, "HEAVY_GUARD_NO_SKIP": "1", "HEAVY_GUARD_EXCLUSIVE": "1"}
    proc = subprocess.Popen(cmd, cwd=str(repo), env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    out = []
    rerun_at, before_rerun = None, set()
    for line in proc.stdout:
        sys.stderr.write(line)  # live progress; stdout stays for the result lines
        if line.startswith(RERUN_MARK):  # the first try failed under load: count the rerun only
            out, rerun_at = [], time.time()
            before_rerun = set(new_xcresults(start, app))  # the failed try has exited: all its bundles exist
            continue
        out.append(line)
    code = proc.wait()
    text = "".join(out)
    return code, text, round(time.time() - start, 1), "heavy-guard: ran under load" in text, rerun_at, before_rerun


def write_index(out_dir, data):
    rows = "".join(f'<figure><img src="{html.escape(s["path"])}" width="240"><figcaption>{html.escape(s["path"])} '
                   f'({s["appearance"]})</figcaption></figure>' for s in data["screenshots"])
    status = "Ready" if data["ready"] else ("Override: " + data["override"] if data["override"] else
                                            "Missing: " + "; ".join(data["missing"]))
    t = data["tests"]
    (out_dir / "index.html").write_text(
        "<!doctype html><meta charset=utf-8><title>%s %s (%s)</title><body style='font-family:system-ui'>"
        "<h1>%s %s (build %s)</h1><p>%s</p><p>Commit %s · %d passed, %d failed, %d skipped · exit %s%s</p>%s"
        % (html.escape(data["app"]), html.escape(str(data["version"])), html.escape(str(data["build"])),
           html.escape(data["app"]), html.escape(str(data["version"])), html.escape(str(data["build"])),
           html.escape(status), data["commit"][:10], t["passed"], t["failed"], t["skipped"], t["exit_code"],
           " · ran under load" if data["under_load"] else "", rows))


def add_handoff_line(repo, build, reason):
    path = Path(repo, "HANDOFF.md")
    line = f"Released build {build} with override: {reason} ({dt.date.today().isoformat()})."
    try:
        text = path.read_text()
    except OSError:
        text = ""
    if "- **Done:** " in text:
        text = text.replace("- **Done:** ", f"- **Done:** {line} ", 1)
    else:
        text = text.rstrip("\n") + ("\n\n" if text else "") + f"- {line}\n"
    path.write_text(text)


# Files that change what the phone shows. Tests, docs, scripts and release evidence don't.
PHONE_EXT = (".swift", ".plist", ".strings", ".xcstrings", ".entitlements", ".storyboard", ".json", ".png", ".xcconfig")
NOT_PHONE_DIRS = ("release-evidence/", "docs/", "scripts/", ".github/", "reference/", "cases/", "spec/")
PR_RE = re.compile(r"\s*\(#(\d+)\)$")
MAX_CHANGES = 15
MAX_APPS = 8


def phone_file(path):
    top = path.split("/", 1)[0]
    if path.startswith(NOT_PHONE_DIRS) or "/" in path and top.endswith("-evidence") \
            or "/" not in path and not path.endswith(PHONE_EXT):
        return False
    parts = path.split("/")
    if any(p.endswith(("Tests", "UITests")) or p == "Tests" for p in parts[:-1]) or parts[-1] == "Package.swift":
        return False
    return path.endswith(PHONE_EXT) or ".xcassets/" in path


def previous_release(repo, build):
    """(build, commit) of the newest release-evidence build before `build` that reached TestFlight, or (None, None).
    Uploaded = `uploaded_at` (testflight.sh stamps it after the upload); a file from before that field counts when it
    was ready, since only uploaded builds' evidence was committed. A failed attempt never becomes the baseline."""
    best = (None, None)
    for f in (Path(repo) / "release-evidence").glob("*/evidence.json"):
        b = f.parent.name
        if build and b >= build:
            continue
        try:
            d = json.loads(f.read_text())
        except (OSError, ValueError):
            continue
        c = d.get("commit")
        uploaded = d.get("uploaded_at") or ("uploaded_at" not in d and d.get("ready") and "changes" not in d)
        if c and uploaded and (best[0] is None or b > best[0]):
            best = (b, c)
    return best


def changes_since(repo, base, head):
    """Commits in base..head, newest first, as {title, pr, phone}; [] when base is unknown or not an ancestor."""
    if not base or subprocess.run(["git", "-C", str(repo), "merge-base", "--is-ancestor", base, head],
                                  capture_output=True).returncode:
        return []
    out = []
    for row in git(repo, "log", "--first-parent", "--format=%H%x1f%s", f"{base}..{head}").splitlines():
        sha, _, subject = row.partition("\x1f")
        files = [f for f in git(repo, "diff-tree", "--no-commit-id", "--name-only", "-r", "-m", "--first-parent",
                                sha).splitlines() if f]
        if files and all(f.startswith("release-evidence/") for f in files):
            continue  # an evidence-only commit changes nothing on the phone or in the code
        m = PR_RE.search(subject)
        out.append({"title": PR_RE.sub("", subject).strip(), "pr": int(m.group(1)) if m else None,
                    "phone": any(phone_file(f) for f in files)})
    return out[:MAX_CHANGES]


def release_summary(data):
    changes = data.get("changes") or []
    return {
        "app": data.get("app"), "version": data.get("version"), "build": data.get("build"),
        "commit": data.get("commit"), "ready": bool(data.get("ready")), "override": data.get("override"),
        "tests_passed": (data.get("tests") or {}).get("passed"),
        "screens": len(data.get("screenshots") or []), "under_load": bool(data.get("under_load")),
        "at": data.get("created_at"), "baseline": data.get("baseline"),
        "changes": [c["title"] for c in changes],
        "checks": [c["title"] for c in changes if c.get("phone")],
    }


def feed_envelope(data, now=None, previous=None):
    """Hive feed file `releases` (schema 1): this release at the top level (as before), and `apps`, the newest release
    of each app, this one first, merged from the `previous` feed file; docs/hive-feed.md has the fields."""
    now = now or dt.datetime.now(dt.timezone.utc)
    this = release_summary(data)
    apps = [this]
    old = (previous or {}).get("summary") or {}
    seen = {this["app"]}
    for r in old.get("apps") or ([dict(old, apps=None)] if old.get("app") else []):
        r = {k: v for k, v in r.items() if k != "apps"}
        if r.get("app") and r["app"] not in seen:
            seen.add(r["app"])
            apps.append(r)
    apps = [apps[0]] + sorted(apps[1:], key=lambda r: r.get("at") or "", reverse=True)
    return {
        "schema": 1,
        "app": "releases",
        "written_at": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "stale_after_minutes": 60 * 24 * 30,
        "summary": dict(this, apps=apps[:MAX_APPS]),
    }


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    if argv[:1] == ["--uploaded"]:  # testflight.sh, after the upload succeeded
        if len(argv) != 2:
            print("usage: evidence.py --uploaded <evidence.json>", file=sys.stderr)
            return 2
        f = Path(argv[1])
        d = json.loads(f.read_text())
        d["uploaded_at"] = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        f.write_text(json.dumps(d, indent=2) + "\n")
        return 0
    if argv[:1] == ["--feed"]:  # testflight.sh: evidence.json -> Hive feed file, on stdout
        if len(argv) not in (2, 4) or (len(argv) == 4 and argv[2] != "--previous"):
            print("usage: evidence.py --feed <evidence.json> [--previous <releases.json>]", file=sys.stderr)
            return 2
        previous = None
        if len(argv) == 4:
            try:  # no or unreadable previous feed: this release alone
                previous = json.loads(Path(argv[3]).read_text())
            except (OSError, ValueError):
                previous = None
        print(json.dumps(feed_envelope(json.loads(Path(argv[1]).read_text()), previous=previous), indent=2))
        return 0
    ap = argparse.ArgumentParser(description="Release evidence pack for a Hive app (see the file header).")
    ap.add_argument("repo")
    ap.add_argument("--build", help="build number (default: CURRENT_PROJECT_VERSION in the Xcode project)")
    ap.add_argument("--app", help="app / Xcode project name (default: the repo folder name)")
    args = ap.parse_args(argv)
    repo = Path(args.repo).resolve()
    if not (repo / ".git").exists() and not git(repo, "rev-parse", "--git-dir").strip():
        print(f"evidence: {repo} is not a git repo", file=sys.stderr)
        return 2
    app = args.app or repo.name
    override = os.environ.get("HIVE_EVIDENCE_OVERRIDE", "").strip() or None
    missing = []

    dirty = dirty_files(repo)
    if dirty:
        # Refuse before running anything: the proof must match what ships.
        missing.append(f"uncommitted changes ({', '.join(dirty[:5])}{', ...' if len(dirty) > 5 else ''})")
        print("\n".join("- " + m for m in missing))
        print("Missing: " + "; ".join(missing))
        return 1

    version, build = build_settings(repo, app)
    build = args.build or build
    if not build:
        missing.append("no build number (CURRENT_PROJECT_VERSION in the Xcode project, or --build)")
    missing.extend(missing_privacy_manifests(repo, app))
    commit = git(repo, "rev-parse", "HEAD").strip()
    baseline, base_commit = previous_release(repo, build)
    changes = changes_since(repo, base_commit, commit)

    cmds = test_commands(project_test_line(repo))
    started = time.time()
    if cmds:
        code, output, seconds, under_load, rerun_at, before_rerun = run_tests(repo, app, cmds)
    else:
        missing.append("no test command in PROJECT.md")
        code, output, seconds, under_load, rerun_at, before_rerun = None, "", 0.0, False, None, set()
    out_dir = repo / "release-evidence" / (build or "unknown")
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / ".gitignore").write_text("# Only evidence.json is committed; screenshots and index.html stay local.\n"
                                       "*\n!.gitignore\n!evidence.json\n")
    screens = []
    bundles = [b for b in new_xcresults(rerun_at or started, app) if b not in before_rerun] if cmds else []
    # xcodebuild tests count once, from this run's .xcresult bundles (all of them: a unit run and a UI run each
    # make one); without any bundle, xcodebuild's printed summary is the fallback.
    summaries = [c for c in (xcresult_counts(b) for b in bundles) if c]
    counts = parse_counts(without_xcodebuild(output) if summaries else output)
    for xc in summaries:
        for k in ("passed", "failed", "skipped"):
            counts[k] += xc[k]
        counts["found"] = True
    for b in bundles:
        screens += export_screens(b, out_dir, taken={x["path"] for x in screens})
    if cmds and code != 0:
        missing.append(f"tests failed (exit {code})")
    if cmds and not counts["found"]:
        missing.append("no test summary in the test output")
    elif cmds and counts["failed"]:
        missing.append(f"{counts['failed']} tests failed")
    if not screens:
        missing.append("no screenshots (the UI tests attached no iPhone images in this run)")

    ready = not missing
    data = {
        "schema": SCHEMA,
        "app": app,
        "version": version,
        "build": build,
        "run": build,  # Bay Ridge harness naming: runs/<run> compared against runs/<baseline>
        "baseline": baseline,
        "changes": changes,
        "commit": commit,
        "test_command": " && ".join(cmds) if cmds else None,
        "tests": {"passed": counts["passed"], "failed": counts["failed"], "skipped": counts["skipped"],
                  "exit_code": code, "duration_s": seconds},
        "suites": [{"name": "project-test-command", "exit": code}],
        "under_load": under_load,
        "quiet_rerun": rerun_at is not None,
        "xcresult": [str(b) for b in bundles],
        "screenshots": screens,
        "ready": ready,
        "missing": missing,
        "override": override if not ready else None,
        "created_at": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    }
    (out_dir / "evidence.json").write_text(json.dumps(data, indent=2) + "\n")
    write_index(out_dir, data)
    for m in missing:
        print("- " + m)
    print(f"evidence: {out_dir / 'evidence.json'}")
    if ready:
        print(f"Ready: {counts['passed']} tests pass, {len(screens)} screens")
        return 0
    if override:
        add_handoff_line(repo, build or "unknown", override)
        print(f"Override: {override}")
        return 0
    print("Missing: " + "; ".join(missing))
    return 1


if __name__ == "__main__":
    sys.exit(main())
