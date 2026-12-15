# Hive Drop

Shared Google Drive folder queue (`My Drive/Hive Drop/`) connecting iOS Hive apps and AI agents to Mac-only batch engines (such as HiveBeat's Guitar Arranger).

## Folder Layout

```text
My Drive/Hive Drop/
  <service>/
    inbox/<job-id>/      # Inputs uploaded first; job.json written last
    working/<job-id>/    # Claimed by the Mac dispatcher (timeout: 2 hours)
    outbox/<job-id>/     # Finished outputs + result.json (done or needs_review)
    failed/<job-id>/     # Failed job + result.json (status: failed, error)
```

## Schemas (v1)

### `job.json` (written last)
```json
{
  "schema": 1,
  "service": "guitar-arranger",
  "job_id": "a1b2c3d4",
  "created_at": "2026-12-15T12:00:00Z",
  "sender": "iphone",
  "inputs": ["minuet.pdf"],
  "options": {"allow_other_tunings": true, "allow_capo": true},
  "revision": 1
}
```

### `result.json`
```json
{
  "schema": 1,
  "job_id": "a1b2c3d4",
  "status": "done",
  "finished_at": "2026-12-15T12:03:00Z",
  "outputs": ["Minuet a1b2c3d4.musicxml", "Minuet a1b2c3d4.pdf", "Minuet a1b2c3d4.mid"],
  "notes": ["Tuning: standard, no capo"],
  "error": null
}
```

## Submitting from an Agent or Script

1. Create `My Drive/Hive Drop/<service>/inbox/<job-id>/`.
2. Copy all input files into that folder.
3. Write `job.json` **last** (atomically via `.tmp` rename).
4. Poll `outbox/<job-id>/result.json` or `failed/<job-id>/result.json`.

## Mac Dispatcher

`scripts/hive_drop/dispatcher.py` reads `scripts/hive_drop/services.json`, verifies inputs are materialized local files (not Drive online-only placeholders), runs handlers through `heavy-guard`, and moves results into `outbox/` or `failed/`. Install `scripts/hive_drop/com.noahdabney.hive-drop.plist` in `~/Library/LaunchAgents/` to run every 60 seconds.
