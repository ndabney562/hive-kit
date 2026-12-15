"""Hive Drop dispatcher: watches My Drive/Hive Drop/<service>/inbox and runs registered handlers.

Layout per service:
  <root>/<service>/{inbox,working,outbox,failed}/<job-id>/
"""
from __future__ import annotations

import argparse
import json
import shlex
import shutil
import subprocess
import sys
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Callable

SCHEMA = 1
HEAVY_GUARD = Path.home() / "agent-rules" / "scripts" / "heavy-guard"


@dataclass(frozen=True)
class JobEvent:
    service: str
    job_id: str
    status: str
    detail: str = ""


def _utc_now() -> datetime:
    return datetime.now(timezone.utc)


def _iso(dt: datetime) -> str:
    return dt.astimezone(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")


def is_real_file(path: Path) -> bool:
    """Return True only when `path` is a materialized local file with >0 bytes readable."""
    try:
        st = path.stat()
        if not path.is_file() or st.st_size <= 0:
            return False
        with path.open("rb") as fh:
            chunk = fh.read(1)
        return len(chunk) == 1
    except OSError:
        return False


def _write_result(out_dir: Path, job_id: str, status: str, *, error: str | None = None,
                  outputs: list[str] | None = None, notes: list[str] | None = None,
                  now: Callable[[], datetime] = _utc_now) -> None:
    out_dir.mkdir(parents=True, exist_ok=True)
    payload = {
        "schema": SCHEMA,
        "job_id": job_id,
        "status": status,
        "finished_at": _iso(now()),
        "outputs": outputs or [],
        "notes": notes or [],
        "error": error,
    }
    tmp = out_dir / "result.json.tmp"
    tmp.write_text(json.dumps(payload, indent=2, ensure_ascii=False) + "\n")
    tmp.replace(out_dir / "result.json")


def _move_dir(src: Path, dst: Path) -> None:
    dst.parent.mkdir(parents=True, exist_ok=True)
    if dst.exists():
        shutil.rmtree(dst)
    shutil.move(str(src), str(dst))


def _load_job_json(job_dir: Path) -> dict | None:
    jf = job_dir / "job.json"
    if not jf.is_file():
        return None
    try:
        data = json.loads(jf.read_text())
        return data if isinstance(data, dict) else None
    except (OSError, json.JSONDecodeError):
        return None


def _read_started_at(working_dir: Path) -> datetime | None:
    marker = working_dir / ".started_at"
    if marker.is_file():
        try:
            raw = marker.read_text().strip()
            return datetime.fromisoformat(raw.replace("Z", "+00:00"))
        except ValueError:
            pass
    try:
        return datetime.fromtimestamp(working_dir.stat().st_mtime, tz=timezone.utc)
    except OSError:
        return None


def _emit(emit_feed: Callable[[JobEvent], None] | None, event: JobEvent) -> None:
    if emit_feed is not None:
        emit_feed(event)


def _check_inputs_ready(job_dir: Path, job: dict, is_real: Callable[[Path], bool]) -> tuple[bool, str]:
    inputs = job.get("inputs") or []
    for name in inputs:
        p = (job_dir / str(name)).resolve()
        if p.parent != job_dir.resolve():
            return False, f"invalid input path: {name}"
        if not is_real(p):
            return False, f"input not yet downloaded or placeholder: {name}"
    for p in job_dir.iterdir():
        if p.name.startswith("leadsheet") and p.suffix == ".musicxml":
            if not is_real(p):
                return False, f"lead sheet not yet downloaded: {p.name}"
    return True, ""


def _bump_retries(job_dir: Path) -> int:
    rf = job_dir / ".retries"
    count = 0
    if rf.is_file():
        try:
            count = int(rf.read_text().strip())
        except ValueError:
            count = 0
    count += 1
    rf.write_text(str(count))
    return count


def dispatch_once(
    root: Path,
    services: dict[str, str],
    *,
    run: Callable[..., subprocess.CompletedProcess] = subprocess.run,
    now: Callable[[], datetime] = _utc_now,
    is_real: Callable[[Path], bool] = is_real_file,
    emit_feed: Callable[[JobEvent], None] | None = None,
    max_placeholder_retries: int = 3,
    timeout_hours: float = 2.0,
    use_heavy_guard: bool = True,
) -> list[JobEvent]:
    root = Path(root)
    events: list[JobEvent] = []

    for service, cmd_template in services.items():
        svc_dir = root / service
        inbox = svc_dir / "inbox"
        working = svc_dir / "working"
        outbox = svc_dir / "outbox"
        failed = svc_dir / "failed"
        for d in (inbox, working, outbox, failed):
            d.mkdir(parents=True, exist_ok=True)

        # 1. Timeout stale working jobs (> timeout_hours)
        cutoff = now() - timedelta(hours=timeout_hours)
        for wjob in sorted(p for p in working.iterdir() if p.is_dir()):
            started = _read_started_at(wjob)
            if started is not None and started < cutoff:
                job_id = wjob.name
                dst = failed / job_id
                _move_dir(wjob, dst)
                _write_result(dst, job_id, "failed", error="timed out", now=now)
                ev = JobEvent(service, job_id, "failed", "timed out")
                events.append(ev)
                _emit(emit_feed, ev)

        # 2. Scan inbox
        for ijob in sorted(p for p in inbox.iterdir() if p.is_dir()):
            job_id = ijob.name
            job = _load_job_json(ijob)
            if job is None:
                continue  # job.json written last; ignore incomplete uploads

            ready, reason = _check_inputs_ready(ijob, job, is_real)
            if not ready:
                tries = _bump_retries(ijob)
                if tries >= max_placeholder_retries:
                    dst = failed / job_id
                    _move_dir(ijob, dst)
                    _write_result(dst, job_id, "failed", error=reason, now=now)
                    ev = JobEvent(service, job_id, "failed", reason)
                    events.append(ev)
                    _emit(emit_feed, ev)
                continue

            # Revision superseding: if a working job with the same id exists and inbox has higher revision, supersede it.
            wjob = working / job_id
            if wjob.exists():
                old_job = _load_job_json(wjob) or {}
                old_rev = int(old_job.get("revision") or 1)
                new_rev = int(job.get("revision") or 1)
                if new_rev > old_rev:
                    shutil.rmtree(wjob)
                else:
                    continue

            _move_dir(ijob, wjob)
            (wjob / ".started_at").write_text(_iso(now()))
            start_ev = JobEvent(service, job_id, "working", "")
            events.append(start_ev)
            _emit(emit_feed, start_ev)

            out_stage = wjob / ".out"
            out_stage.mkdir(parents=True, exist_ok=True)
            argv = shlex.split(cmd_template.format(job_dir=shlex.quote(str(wjob)), out_dir=shlex.quote(str(out_stage))))
            if use_heavy_guard and HEAVY_GUARD.is_file():
                argv = [str(HEAVY_GUARD), "--", *argv]

            try:
                proc = run(argv, capture_output=True, text=True, check=False)
                rc = proc.returncode
                stderr = (proc.stderr or "").strip()
            except Exception as exc:  # noqa: BLE001
                rc = 1
                stderr = str(exc)

            res_path = out_stage / "result.json"
            result_data = None
            if res_path.is_file():
                try:
                    result_data = json.loads(res_path.read_text())
                except (OSError, json.JSONDecodeError):
                    result_data = None

            status = (result_data or {}).get("status")
            if rc == 0 and status in ("done", "needs_review"):
                dst = outbox / job_id
                _move_dir(out_stage, dst)
                shutil.rmtree(wjob, ignore_errors=True)
                ev = JobEvent(service, job_id, status, "")
                events.append(ev)
                _emit(emit_feed, ev)
            else:
                err = (result_data or {}).get("error") or stderr or f"handler exited {rc}"
                dst = failed / job_id
                _move_dir(wjob, dst)
                _write_result(dst, job_id, "failed", error=err, now=now)
                ev = JobEvent(service, job_id, "failed", err)
                events.append(ev)
                _emit(emit_feed, ev)

    return events


def default_drive_root() -> Path:
    candidates = sorted(Path.home().glob("Library/CloudStorage/GoogleDrive-*/My Drive/Hive Drop"))
    if candidates:
        return candidates[0]
    return Path.home() / "Library" / "CloudStorage" / "GoogleDrive" / "My Drive" / "Hive Drop"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Hive Drop dispatcher")
    parser.add_argument("--root", type=Path, default=default_drive_root())
    parser.add_argument("--services", type=Path, default=Path(__file__).with_name("services.json"))
    args = parser.parse_args(argv)
    services = json.loads(args.services.read_text())
    events = dispatch_once(args.root, services)
    for ev in events:
        print(f"{ev.service}/{ev.job_id}: {ev.status}" + (f" ({ev.detail})" if ev.detail else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
