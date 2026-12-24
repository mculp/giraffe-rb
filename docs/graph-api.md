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
signature. A stored run never changes its template or other runs. The one change it
accepts is a controller-validated insertion of a node into that run's own graph
(see [per-run revisions](#per-run-workflow-revisions)). `graph_editing` stays false
because a client still cannot supply a graph, only ask for a validated insertion.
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

## Per-run workflow revisions

The pinned snapshot is revision 1 of `run.state.jsonl`. Each accepted edit appends a
state row carrying a `workflow_revision` record (`id`, `parent_revision_id`, `actor`,
`request_id`, `run_id`, `insertion_point`) and the updated `workflow_snapshot`. Earlier
rows are never rewritten, so replaying the journal reproduces the workflow in force at each
step. `RunState` validates the linked chain and admission reads the active revision.
Completed attempts and still-valid verification evidence are untouched, and the shared
template and other runs never change.

An edit has two states. A **proposed** edit is a dry run: `enforced` is false and it must
never be shown as protection. An **accepted** edit is committed and enforced at Publish
admission immediately. Confirmation holds the coordinator lock (the one Publish admission
holds across workflow checks and lease creation) and the state journal lock, but not the
harness lock, so a gate can be added while Build or Verify is running. If a Publish attempt
is open or closed, or a publish event exists, the edit is refused as **too late** and the
graph stays unchanged. Every refusal leaves the graph unchanged and explains why.

The harness saves state while an edit lands, so both append under the state journal's
exclusive lock, with the read of the latest row and the append in one critical section. A
harness save continues from the workflow revision in force and never writes a stale snapshot
over an accepted edit. A live edit is not compared with the journal revision, which the
harness advances on every save. It is checked against `workflow_revision_id` via
`expected_revision` instead (returning `workflow_conflict` if stale), and a retried
confirmation returns the original result, still marked enforced.

`catalog_nodes` lists every node type (approval, question, review, check, tool, custom) with what it
requires, what it can do and, for the current run, whether it is available and why not.
Only Human Approval before Publish is executable in a live run. `propose_edit` and
`confirm_edit` take `node_type` and `before`, or one `text` sentence such as “Add a Human
Approval gate before Publish”; both routes parse to the same payload and use the same
validator. Read-only `catalog_nodes` and `propose_edit` never write request receipts.
`request_changes` records `ChangesRequested` with the actor, request ID and an
optional note, leaves publication blocked and the run paused. Only an explicit `approve`
grants approval, never an answer, comment, model output or resume, and an approval is
bound to the candidate commit and gate.

## Local observer

`giraffe observe --runs-dir DIR` returns schema version 1, a newest-first `runs`
array and the number of unreadable summaries skipped. Each entry identifies the
run, ticket ID and title, created time, revision and status. The observer reads
only the last state record for each summary, plus the journals and stored output
of a run whose test selector has recorded an attempt. Each of those reads has a
size limit. Treat a listed `draft_pr` as reported metadata until opening the run.
A selected run's entry uses its validated status and revision.

An entry also has these fields. A field that does not apply, or that a damaged
record leaves unreadable, is absent. None is ever null.

| Field | Runs | Value |
| --- | --- | --- |
| `charged_usd`, `settled_usd`, `reserved_usd` | All | Conservative total, settled spend and held reservations at the entry's `revision` |
| `kind`, `parent_run_id` | Project, milestone and issue runs; `parent_run_id` only on a child | `project`, `milestone` or `issue`, and the parent's run ID |
| `project_mode` | Project runs from a preset | `stack` or `prototype` |
| `children_total`, `children_delivered` | Project runs | Children launched or still pending, and those whose own entry says `delivered` |
| `child_launch_errors_count` | Project runs | Children with a recorded launch error. The error text is only in the selected run. |
| `selector_summary` | Runs with a current test selection | The object below |

`selector_summary` has `role`, `tool`, `total_count` (every selected test),
`selected_count` (how many of them the selected run's preview lists) and
`truncated` (whether the preview leaves any out). Show `total_count` to a reader.
It can also have `fallback`, only if the tool reported it or selected nothing;
`reason`, one line of up to 200 characters without secrets or host paths; and
`ran_count`, how many tests the tool that read the selection and finished last
says it ran, absent if that tool gave no list. The selected paths are never
listed. A selection made before a repair is not current.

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

Every attempt row, including gate, approval and tool attempts, carries `started_at` and
`finished_at` (ISO 8601 strings, or null when no event or record gave the time), `active`,
`active_models` and `model_history`. Times come from the attempt's start and done events in the
whole event log, not the page. `active` is true only while the attempt is open and the run is
running; billing and reservations never set it. Cancelling a run leaves its open attempt inactive
with a null `finished_at`. `model_history` lists each model call of the attempt in dispatch order
as `{model, state}`, where `model` is what the runner resolved (null for the scripted runner) and
`state` is `running`, `finished`, `failed` or `interrupted`. `active_models` names the models whose
calls are executing now, so it is empty while a stage runs its checks. Both lists are empty for an
attempt with no calls and for calls recorded before models were kept.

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
| `runs.request_changes` | `id`, `revision`, `request_id`, `question_id`, optional `note` | Records `ChangesRequested`; publication stays blocked and the run paused |
| `runs.catalog_nodes` | `id`, `revision`, `request_id`, optional `before` | Node types with requirements, abilities and availability reasons |
| `runs.propose_edit` | `id`, `revision`, `request_id`, `node_type` and `before`, or `text`, optional `expected_revision` | Dry-run proposal (`status: "proposed"`, `enforced: false`) with the affected path |
| `runs.confirm_edit` | Same as `propose_edit` (with its own retry-stable `request_id`) | Appends a revision (`status: "accepted"`, `enforced: true`), or a refusal such as too late |
| `runs.resume` | `id`, `revision`, `request_id` | Accepted background writer |
| `runs.cancel` | `id`, `revision`, `request_id` | Recorded cancellation request |
| `runs.sync` | `id`, `revision`, `request_id` | Explicit mirror sync |

The worker supplies `action` without the `runs.` prefix. On review and start it
resolves the issue via Orca and replaces `issue` with a `ticket` containing
`id`, `title`, `description` and optional `url`. Ticket bodies and answers go
over stdin. The panel cannot supply a ticket body, executable, config, path,
shell command or arbitrary graph. It can ask only for a validated insertion
(`propose_edit`, `confirm_edit`); the controller decides.

Review binds the request ID, resolved workflow digest, configuration, ticket and base SHA.
Start recomputes it, rejects changes, and pins that SHA before starting the
writer. The digest detects stale input. It provides no authentication.
Each accepted run command returns `status: "accepted"`, `run_id` and `request_id`;
edit commands instead return `catalog`, `proposed`, `accepted` or `changes_requested`.
The CLI accepts the same commands (`catalog_nodes`, `propose_edit`, `confirm_edit`,
`request_changes`) and `--actor`.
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
