# Live graph boundary, v1

`GraphView` separates a workflow definition from a run's progress and evidence. A future HTTP/SSE
service can wrap these read methods without teaching a browser how private journals work.

`graph` returns `schema_version`, `run_id`, metadata `revision`, execution-event `cursor`,
`graph_version` (SHA-256 of the definition), `definition`, node states, attempt identities, artifact
identities and hashes, open questions, candidate SHA, errors, and terminal status. Node states are
`blocked`, `runnable`, `active`, `waiting_for_answers`, `completed`, `failed`, `paused`, `cancelled`, `unconfirmed` and `retired`. Completion
of PUBLISH is separate from terminal DONE. Evidence retains its `current`, `invalidated`, or
`superseded` status; the UI must not paint an old candidate's proof green for a new candidate.

`events --after N` returns ordered existing execution envelopes with stable sequence numbers and the
next cursor. Reconnecting clients request their last cursor; an ahead-of-history cursor is refused.
Metadata revisions and execution cursors are different: an answer or model-cost update can change
metadata without adding an execution event. For now clients refresh the snapshot when either changes;
a future SSE service should carry both cursors. Temper's live metadata and event kinds can provide
remote readers with the same information; checkpoints additionally indicate recoverable durability.
The CLI snapshot currently reads the execution host's local journals.

The [local commands](#local-commands) use request IDs and expected revisions. Do not serve arbitrary
run paths, full configuration, prompt snapshots, or local file contents to a browser.
Authentication, authorization, streaming transport and remote-reader indexing remain outside the local interface.

## Definitions and runs

[Workflow Studio](workflows.md) edits templates through separate local commands.
Each new run pins a versioned snapshot with its resolved steps, directed dependencies,
ancestor revisions, check and model configuration digest, and coordinator contract
signature. A stored run cannot change templates, so `graph_editing` stays false.
Older runs retain their original coordinator behavior. A changed contract prevents
execution of an incompatible snapshot until a compatible engine is available.

The unchanged default keeps the original graph response. A custom graph contains
the supported steps through its chosen endpoint, including added nodes and the
Verify → Build repair edge where applicable. A node can have a `kind`, display
`name`, insertion point `before`, `candidate_sha` and `approved_at`. Gate attempts
carry their own IDs and results in the state journal. They can change the metadata
revision without changing the coordinator event cursor. Attempts for earlier inputs
are marked `superseded`. An added node can block a coordinator lease. Only the
coordinator can accept the evidence for a core stage.

## Local observer

`giraffe observe --runs-dir DIR` returns schema version 1, a newest-first `runs`
array and the number of unreadable summaries skipped. Each entry identifies the
run, ticket ID and title, created time, revision and status. The observer reads
only the last state record for each summary. Treat a listed `draft_pr` as
reported metadata until opening the run. A selected run's entry uses its
validated status and revision.

`giraffe observe UUID --runs-dir DIR [--after N]` includes the selected `run`.
The ID selects an indexed child directory. An unknown or ambiguous ID is refused.
The coordinator projects dependencies, blockers, attempts, artifact identities
and their status from recorded evidence. It skips live worktree and remote checks,
so the result can explain progress but cannot authorize a transition. The observer
never loads the run's backend. It omits paths to journals, raw config, answers,
prompt snapshots and evidence bodies. Ticket titles, open questions and recorded
errors are operator-visible text and can contain project information.

The snapshot includes the ordered supported `steps`, projected `nodes`, an optional
`workflow` summary with its version and digest, the graph digest, candidate SHA, terminal flag, cancellation request,
storage status, budget, charges and reservations. Artifact rows also carry the
producing attempt ID. `cursor` is the complete event count. The default page is
the latest 100 events. Pass `next_cursor` as `--after` to fetch up to 100 subsequent
events. Use the new snapshot on every response, even with an empty page. Keep
events only for the same run ID. A sequence outside the current history is refused.

The selected run also includes `publication`. It is null until the current
candidate has a closed Publish attempt, a publish event and a matching draft
manifest. The object contains `repository`, `number`, `head_sha` and `github_com`.
The flag is true only for the canonical GitHub.com URL of that repository and
PR number. The recorded URL stays private. The object remains available on
an empty event page. It describes the draft at publication
time. An observer never contacts GitHub to refresh a PR's current state.

If a run claims a draft or a closed Publish claims success without that
evidence, `graph`, `status` and the selected run in `observe` report
`unconfirmed`. A closed Publish with no matching record also displays
`unconfirmed`. Attempt results and execution events retain their original
values for diagnosis. No control actions are offered for this state.
Corrupt or missing artifact bytes can still cause the read to fail.

## Local commands

`giraffe control --config FILE` accepts one JSON object on stdin, up to 512 KiB.
It writes JSON to stdout on success and JSON to stderr on failure. This interface
is for a trusted local caller. The [Orca worker](../plugins/giraffe/worker.mjs)
gets paths from operator settings and accepts only the following panel methods.
With only a runs directory configured, the worker supports `runs.observe` via
the local observer and refuses all other operations.

| Panel method | Panel fields | Result |
| --- | --- | --- |
| `runs.observe` | Optional `id`, then optional `after` | Observer response plus a project summary and the selected run's available `actions` |
| `runs.workflows` | Empty object | Catalog, library revision, entries with editable `template` and resolved `plan` |
| `runs.validate_workflow` | `template` | Compiled plan without persisting it |
| `runs.save_workflow` | `template`, library `revision` | Updated library and new revision after validating all descendants |
| `runs.review` | `issue`, optional `workflow_id` | Issue ID and title, effective `workflow`, project, `base_sha`, `fingerprint` and new `request_id` |
| `runs.start` | Same `issue` and `workflow_id`, `fingerprint`, `request_id` from review | Accepted background run |
| `runs.answer` | `id`, `revision`, `request_id`, `question_id`, `answer` | Saved answer of up to 16 KiB |
| `runs.approve` | `id`, `revision`, `request_id`, `question_id` | Explicit approval for the current inputs, followed by a paused run |
| `runs.resume` | `id`, `revision`, `request_id` | Accepted background writer |
| `runs.cancel` | `id`, `revision`, `request_id` | Recorded cancellation request |
| `runs.sync` | `id`, `revision`, `request_id` | Explicit mirror sync |

The worker supplies `action` without the `runs.` prefix. On review and start it
resolves the issue via Orca and replaces `issue` with a `ticket` containing
`id`, `title`, `description` and optional `url`. Ticket bodies and answers go
over stdin. The panel cannot supply a ticket body, executable, config, path,
shell command or graph transition.

Review binds the request ID, resolved workflow digest, configuration, ticket and base SHA.
Start recomputes it, rejects changes, and pins that SHA before starting the
writer. The digest detects stale input. It provides no authentication.
Each accepted run command returns `status: "accepted"`, `run_id` and `request_id`.
The run ID and request ID are UUIDs. Reuse the same request and payload after
a lost response. See [request receipts](running.md#background-execution).

Template saves use a separate optimistic lock. The latest library `revision` is a
digest and the editable template's `version` is an integer. Submit version zero
for a new ID. A conflict returns `workflow_conflict`. Read the library again before
retrying. The saved library holds the latest template for each ID. Each run
retains its own snapshot independently of subsequent saves.

The controller resolves the run by its journal identity and checks the saved
project settings. It derives allowed actions from the writer lock, open
questions, cancellation marker and recorded state. The writer checks the
expected metadata revision under lock. A stale write requires a new observation.
Only the harness and coordinator can admit actual workflow transitions.
