"""Unit tests for scripts/hive_drop/dispatcher.py."""
from __future__ import annotations

import json
import subprocess
import sys
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import dispatcher  # noqa: E402


def _make_job(inbox: Path, job_id: str, *, inputs: list[str] | None = None,
              write_job_json: bool = True, revision: int = 1) -> Path:
    jdir = inbox / job_id
    jdir.mkdir(parents=True, exist_ok=True)
    for name in (inputs or []):
        (jdir / name).write_bytes(b"music-data")
    if write_job_json:
        (jdir / "job.json").write_text(json.dumps({
            "schema": 1,
            "service": "guitar-arranger",
            "job_id": job_id,
            "created_at": "2026-12-15T12:00:00Z",
            "sender": "noah",
            "inputs": inputs or [],
            "options": {},
            "revision": revision,
        }))
    return jdir


class DispatcherTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.services = {"guitar-arranger": "fake-handler {job_dir} {out_dir}"}

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_ignores_folder_without_job_json(self) -> None:
        _make_job(self.root / "guitar-arranger" / "inbox", "j1", inputs=["song.xml"], write_job_json=False)
        events = dispatcher.dispatch_once(self.root, self.services, use_heavy_guard=False)
        self.assertEqual(events, [])
        self.assertTrue((self.root / "guitar-arranger" / "inbox" / "j1").is_dir())

    def test_placeholder_input_retried_then_failed(self) -> None:
        _make_job(self.root / "guitar-arranger" / "inbox", "j2", inputs=["song.xml"])
        for _ in range(2):
            ev = dispatcher.dispatch_once(self.root, self.services, is_real=lambda _p: False,
                                          max_placeholder_retries=3, use_heavy_guard=False)
            self.assertEqual(ev, [])
            self.assertTrue((self.root / "guitar-arranger" / "inbox" / "j2").is_dir())
        ev = dispatcher.dispatch_once(self.root, self.services, is_real=lambda _p: False,
                                      max_placeholder_retries=3, use_heavy_guard=False)
        self.assertEqual(len(ev), 1)
        self.assertEqual(ev[0].status, "failed")
        res = json.loads((self.root / "guitar-arranger" / "failed" / "j2" / "result.json").read_text())
        self.assertEqual(res["status"], "failed")
        self.assertIn("placeholder", res["error"])

    def test_ready_job_runs_and_lands_in_outbox_with_feed_events(self) -> None:
        _make_job(self.root / "guitar-arranger" / "inbox", "j3", inputs=["song.xml"])
        fed: list[dispatcher.JobEvent] = []

        def fake_run(argv, **_kw):
            out_dir = Path(argv[-1])
            (out_dir / "piece.musicxml").write_text("<score-partwise/>")
            (out_dir / "result.json").write_text(json.dumps({
                "schema": 1, "job_id": "j3", "status": "done",
                "finished_at": "2026-12-15T12:01:00Z", "outputs": ["piece.musicxml"], "notes": [], "error": None,
            }))
            return subprocess.CompletedProcess(argv, 0, stdout="ok", stderr="")

        events = dispatcher.dispatch_once(self.root, self.services, run=fake_run,
                                          emit_feed=fed.append, use_heavy_guard=False)
        self.assertEqual([e.status for e in events], ["working", "done"])
        self.assertEqual(fed, events)
        self.assertTrue((self.root / "guitar-arranger" / "outbox" / "j3" / "piece.musicxml").is_file())
        self.assertFalse((self.root / "guitar-arranger" / "working" / "j3").exists())

    def test_handler_failure_moves_to_failed(self) -> None:
        _make_job(self.root / "guitar-arranger" / "inbox", "j4", inputs=["song.xml"])

        def fail_run(argv, **_kw):
            return subprocess.CompletedProcess(argv, 1, stdout="", stderr="boom")

        events = dispatcher.dispatch_once(self.root, self.services, run=fail_run, use_heavy_guard=False)
        self.assertEqual([e.status for e in events], ["working", "failed"])
        res = json.loads((self.root / "guitar-arranger" / "failed" / "j4" / "result.json").read_text())
        self.assertEqual(res["error"], "boom")

    def test_stale_working_job_times_out(self) -> None:
        wjob = _make_job(self.root / "guitar-arranger" / "working", "j5", inputs=["song.xml"])
        old = datetime(2026, 12, 15, 9, 0, 0, tzinfo=timezone.utc)
        (wjob / ".started_at").write_text(old.isoformat().replace("+00:00", "Z"))
        now_dt = old + timedelta(hours=2, minutes=5)
        events = dispatcher.dispatch_once(self.root, self.services, now=lambda: now_dt, use_heavy_guard=False)
        self.assertEqual(len(events), 1)
        self.assertEqual(events[0].status, "failed")
        self.assertEqual(events[0].detail, "timed out")
        self.assertTrue((self.root / "guitar-arranger" / "failed" / "j5" / "result.json").is_file())

    def test_higher_revision_supersedes_working_job(self) -> None:
        _make_job(self.root / "guitar-arranger" / "working", "j6", inputs=["song.xml"], revision=1)
        _make_job(self.root / "guitar-arranger" / "inbox", "j6", inputs=["song.xml"], revision=2)
        seen_rev = []

        def fake_run(argv, **_kw):
            jdir = Path(argv[-2])
            out_dir = Path(argv[-1])
            seen_rev.append(json.loads((jdir / "job.json").read_text())["revision"])
            (out_dir / "result.json").write_text(json.dumps({
                "schema": 1, "job_id": "j6", "status": "done",
                "finished_at": "2026-12-15T12:01:00Z", "outputs": [], "notes": [], "error": None,
            }))
            return subprocess.CompletedProcess(argv, 0, stdout="", stderr="")

        events = dispatcher.dispatch_once(self.root, self.services, run=fake_run, use_heavy_guard=False)
        self.assertEqual(seen_rev, [2])
        self.assertEqual([e.status for e in events], ["working", "done"])


if __name__ == "__main__":
    unittest.main()
