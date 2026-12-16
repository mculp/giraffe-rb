# Giraffe ↔ Orca Items Prototype Contract (`GIR-166`)

This document defines the read/write seam between `mculp/giraffe-rb` (authoritative workflow ledger) and the Orca Items reconciler (`scripts/orca_items_bridge.mjs`, owned by `swarm solomon`) on branch `mculp/gir-166-orca-items-prototype`.

## Authority Invariant

- Giraffe's append-only journal (`run.jsonl`, `run.state.jsonl`, `run.artifacts/`) is the **sole source of truth**.
- Native Orca Items are a deterministic materialized view keyed by `external_key` (`giraffe:<run_id>:run` and `giraffe:<run_id>:<node_id>`).
- Orca Items never mutate Giraffe node completion or bypass verification/approval gates. Every human decision travels through `Giraffe::Control` (`decide_item` -> `approve` / `request_changes` / `answer` / `resume`), preserving `expected_revision`, `Progress#subject`, clean worktree `HEAD == candidate_sha`, secret scanning, and `request_id` idempotency.

## 1. Read Seam — `bin/giraffe items` & `Control` `"project_items"`

CLI:

```sh
bin/giraffe items <run_id> --runs-dir <dir> [--at-revision <n>]
bin/giraffe items <run_id> --config <cfg> [--at-revision <n>]
```

Control (stdin JSON to `bin/giraffe control --config <cfg>`):

```json
{ "action": "project_items", "id": "<run_id>", "at_revision": 12 }
```

(`at_revision` is optional; omitting it reads the live latest revision. Supplying `at_revision` replays the exact journal prefix up to that revision in read-only isolation without mutating the run.)

Response (`schema_version: 1`):

```json
{
  "schema_version": 1,
  "run_id": "<uuid>",
  "revision": 12,
  "workflow_revision_id": "1",
  "run_status": "waiting_for_answers",
  "candidate_sha": "<40-char git sha or null>",
  "ticket": { "id": "DEMO-1", "title": "..." },
  "available_actions": ["approve", "request_changes", "cancel"],
  "run_item": {
    "external_key": "giraffe:<run_id>:run",
    "title": "Giraffe run DEMO-1: ...",
    "done_means": "...",
    "owner": "giraffe:engine",
    "status": "in-progress|waiting|needs-you|done|canceled",
    "status_note": "<<=200 chars when waiting, null otherwise>",
    "summary_markdown": "..."
  },
  "items": [
    {
      "external_key": "giraffe:<run_id>:<node_id>",
      "node_id": "VERIFY",
      "kind": "stage|approval|question|review|check|tool",
      "title": "VERIFY — DEMO-1",
      "done_means": "...",
      "owner": "giraffe:verifier (sonnet)",
      "status": "planned|in-progress|waiting|needs-you|done|canceled",
      "status_note": "<<=200 chars when waiting, null otherwise>",
      "cancel_reason": "<non-empty when canceled, null otherwise>",
      "attempt_count": 2,
      "candidate_sha": "<40-char git sha or null>",
      "artifact_digest": "<64-char sha256 or null>",
      "artifacts": [
        {
          "artifact_id": "<uuid>",
          "family": "verification",
          "attempt_id": "<uuid>",
          "candidate_sha": "<40-char git sha>",
          "content_sha256": "<64-char sha256>",
          "stale": false,
          "integrity": "verified",
          "snapshot_path": "<absolute path to verified read-only artifact file, or null>"
        }
      ],
      "evidence_key": "<64-char sha256 over projected evidence summary>",
      "evidence_markdown": "...",
      "evidence_files": ["<verified snapshot_path values safe for orca bot item comment --file>"],
      "dependencies": ["giraffe:<run_id>:BUILD"],
      "next_step_links": ["giraffe:<run_id>:w-human-approval"],
      "decision": null
    }
  ]
}
```

### Decision Payload (`status == "needs-you"`)

```json
{
  "question_id": "workflow-<uuid>",
  "kind": "approval|question|recurrence_stop|build_interruption",
  "ask": "<single line <=140 chars ending in ?>",
  "options": [
    { "id": "approve", "label": "Approve candidate <short>", "detail": "Approve verified SHA <short> and advance to PUBLISH" },
    { "id": "request_changes", "label": "Request changes", "detail": "Block PUBLISH until candidate is repaired and re-verified" }
  ],
  "recommended": 1,
  "binding": {
    "run_id": "<uuid>",
    "node_id": "w-human-approval",
    "question_id": "workflow-<uuid>",
    "revision": 12,
    "candidate_sha": "<40-char git sha>",
    "verification_sha256": "<64-char sha256>"
  }
}
```

### Status Mapping & Orca Validator Guarantees

- `planned`: scheduled DAG node whose upstream prerequisites have not started yet.
- `in-progress`: open attempt actively executing (`active`).
- `waiting`: blocked/runnable node waiting on active upstream work or a repair loop (`failed` with active repair edge to `BUILD`, or `paused` without error). Always carries `status_note` (`<= 200` chars).
- `needs-you`: open human gate (`approval`, `question`, `recurrence_stop`), `changes_requested`, `build_interruption`, or paused/failed run stopped with an error. Always carries `decision` with single-line `ask` (`<= 140` chars, ending in `?`).
- `done`: authoritative completed node bound to current candidate/prerequisites.
- `canceled`: skipped (`skip.reason`) or cancelled run. Always carries non-empty `cancel_reason`.
- Retired (`SELF-REVIEW`) and `out_of_scope` nodes are omitted from `items`.

## 2. Write Seam — `Control` `"decide_item"`

Input (stdin JSON to `bin/giraffe control --config <cfg>`):

```json
{
  "action": "decide_item",
  "run_id": "<uuid>",
  "node_id": "w-human-approval",
  "question_id": "workflow-<uuid>",
  "expected_revision": 12,
  "expected_candidate_sha": "<40-char git sha>",
  "expected_verification_sha256": "<64-char sha256>",
  "choice": "approve|request_changes|answer|keep_edits|discard_edits|extra_turns",
  "note": "<optional note/answer>",
  "actor": "matt",
  "request_id": "<uuid>",
  "resume": true
}
```

Pre-flight & lock-time checks:

- Rejects mismatched `expected_revision` (`code: "stale_revision"`).
- Rejects missing/mismatched `question_id` or `node_id` (`code: "stale_question"`).
- Rejects `choice: "answer"` on an `approval` gate (`code: "approval_requires_explicit_choice"`).
- Rejects mismatched `expected_candidate_sha` (`code: "stale_candidate"`).
- Rejects mismatched `expected_verification_sha256` (`code: "stale_verification"`).
- Routes through `Giraffe::Control::RunCommands` (`approve` / `request_changes` / `answer` / recovery `resume`), then when `"resume": true` on `approve` or `answer`, runs synchronous foreground resume via `Giraffe::Controller` under `expected_revision` and returns the fresh projection:

```json
{
  "ok": true,
  "action": "approve",
  "resumed": true,
  "run_id": "<uuid>",
  "revision": 16,
  "projection": { "...fresh Items::Projection output..." }
}
```

## 3. Real Scripted Demo Fixture (`scripts/orca_items_demo.rb`)

```sh
ruby scripts/orca_items_demo.rb prepare [--dir <tmp>]
ruby scripts/orca_items_demo.rb verify [--dir <tmp>]
```

- `prepare` creates a real git repo + bare `origin.git`, `giraffe.json` (`checks` passing on SHA #1/#2, `lint` failing on SHA #1 and passing on SHA #2, `finish: "PUBLISH"`, `skips: [REPRODUCE]`, `w-human-approval` before `PUBLISH`), `script.json`, `ticket.json`, and local bare-repo `bin/gh` shim, then runs real `bin/giraffe start`.
- Emits JSON with `run_id`, `config_path`, `runs_dir`, `sha1`, `sha2`, `sha1_failure_revision`, `approval_revision`, `verification_sha256`, `question_id`, and `gh_bin_dir`.
