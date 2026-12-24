# ADR: Workflow Node Granularity (GIR-75)

Status: **Partly implemented.** Added nodes now hold native coordinator attempts and answer through one registry (`lib/giraffe/workflows/node_types/`). `GateRepair`, `fail_tool_gate` and the synthetic `VERIFY` attempt described below are gone. The rest of this record describes the code at the baseline.
Baseline: `origin/main` (`b1daa4ab2bdb05a557baa41437eac7c493cd949a`)
Scope: Decides what a workflow graph node represents and when operations belong inside a named stage. Keeps Ruby class resolution (`Giraffe::Steps.for`) untouched; dispatch mechanism and node granularity are separate decisions.

---

## Decision

**Adopt Option 3 incrementally: Scoped Composite Stages + Single-Operation Nodes.**

1. **Keep single-operation granularity for independently governed nodes** (`approval`, `question`, `check`, `review`, `tool`) and graduate them from the sidecar `runtime["workflow_progress"]` plane into the coordinator's unified node, artifact, and bounded-repair-edge model in `GIR-74`.
2. **Keep `BUILD` as a single composite writer stage.** Do **not** explode plan batches, lint autocorrect, commits, or review-fix rounds into top-level graph nodes. Dynamic cardinality (`1..N` plan steps, `0..K` fix rounds) and atomic write-lint-commit authority belong inside `BUILD`'s single writer lease (`"writer_node": "BUILD"`).
3. **Treat `VERIFY` (not `BUILD`) as the composite stage that benefits from structured sub-operations** (`checks`, `screens`, `ac_audit`, `spec_audit`, `regression`): fixed cardinality, read-only authority, independent evidence, and a clean input boundary for test selectors without duplicating required checks.
4. **Reject Option 2 (flat graph of every individual operation).** It breaks `mutation_guard`, breaks pinned-snapshot immutability on dynamic loops, bloats leases and events by 3–5×, clutters Orca's graph, and still cannot remove internal idempotency code for external or filesystem calls.

Where finer granularity **does not** pay for itself—individual model retries, single shell commands, lint autocorrect before commit, and `BUILD`'s internal plan/fix iterations—retain stage-internal durability (`CallLedger`, `Giraffe-Unit` trailers, `BuildInterruptions`, `StepContext#effect`).

---

## Boundary Definition: Node vs. Stage vs. Implementation Detail

An operation belongs as a **graph node** only when it is the smallest unit with an independent boundary on **at least one** of these axes:

| Axis | Graph Node (single operation) | Composite Stage (named in Orca) | Implementation Detail (inside a node) |
| --- | --- | --- | --- |
| **Evidence** | Emits a durable, SHA-bound output consumed downstream or audited on its own (`verification`, `publish_manifest`, selector `tests`, Sandi `pass`/`counts`). | Rolls up cohesive phase evidence under one stage row (`BUILD` → `build_manifest` + `self_review`; `VERIFY` → `verification`). | Intermediate prompt payloads, stdout excerpts, or refusal reasons kept only in `CallLedger` or temp files. |
| **Permissions** | Distinct capability or authority boundary (`{network, writes}` sandbox, read-only review, external GitHub write, human-only decision). | Holds a shared lease boundary (sole writer lease on `BUILD`; read-only verification on `VERIFY`). | Individual `git` commands or `lint` autocorrect sharing the parent's write lease before commit. |
| **Retry & Invalidation** | Re-runs or invalidates cleanly on its own `candidate_sha` / upstream output digest without redoing unrelated work. | Re-entered as a whole on red edges (`VERIFY -> BUILD`, post-publication gates -> `BUILD`). | Single-call output-validation retry (`Model#ask_with_retry`), `git push` retry, `ChecksCache` lookup. |
| **Cancellation & Pause** | Clean stop/resume boundary with zero uncommitted tree state (`waiting_for_answers`, `approval`, `tool` block). | Owns mid-stage interruption records (`BuildInterruptions`, `StillRed`) when pausing inside a write boundary. | Subprocess termination via `Command` cancellation callback. |
| **Human Control** | Operator can insert before/after, approve, answer, customize, or inspect directly in Orca. | Default unit of operator comprehension (~8–14 rows in Orca's vertical graph). | Prompt assembly, schema validation, trailer adoption (`Batch#left_by_a_crash`). |

**Rule of thumb:** *A model call or shell command is an implementation detail until another node needs its typed output, a sandbox needs distinct permissions for it, a retry needs to skip or repeat it independently, or a person needs to gate or customize it.*

---

## Options Compared

### Option 1 — Current Model (Coarse Core Stages + Pre-Stage Extension Cuts)

Core stages (`Workflows::Contract::STAGES`) live in the coordinator event log (`run.jsonl` + `coordinator-policy-v1.json`). Added nodes (`approval`, `question`, `check`, `review`, `tool`) live in pre-stage cuts (`before: <STAGE>`, `after: [...]`) tracked in `.state.jsonl` under `runtime["workflow_progress"]` and enforced at admission by `Workflows::Admission.check!`.

```mermaid
flowchart LR
  PLAN --> BUILD["BUILD (batches + lint + commit + checks + review + fixes)"]
  BUILD --> SEL["Tool: Test selector (workflow_progress)"]
  SEL --> RUN["Tool: Test runner (workflow_progress)"]
  BUILD --> SANDI["Tool: Sandi (workflow_progress)"]
  RUN --> VERIFY["VERIFY (checks + screens + AC + spec + regression)"]
  SANDI --> VERIFY
  SANDI -. "GateRepair -> fail_tool_gate (synthetic VERIFY)" .-> BUILD
  VERIFY -. "red edge" .-> BUILD
  VERIFY --> APPR["Human Approval (workflow_progress)"]
  APPR --> PUBLISH["PUBLISH (PR summary + push + draft PR)"]
```

### Option 2 — Flat Graph of Single Operations

Every internal step becomes a top-level coordinator node with its own lease, events, artifact family, and Orca row.

```mermaid
flowchart LR
  PLAN --> U1["BUILD-UNIT-1"] --> L1["LINT-1"] --> C1["COMMIT-1"]
  C1 --> UN["BUILD-UNIT-N..."] --> BC["BUILD-CHECKS"] --> BR["BUILD-REVIEW"]
  BR -. "fix loop?" .-> F1["BUILD-FIX-0..K"]
  BR --> SEL["TEST-SELECTOR"] --> VT["VERIFY-TESTS"]
  BR --> VREQ["VERIFY-REQ-CHECKS"]
  BR --> SANDI["SANDI"]
  VT & VREQ & SANDI --> VSCR["VERIFY-SCREENS"] --> VAC["AC-AUDIT"] --> VSPEC["SPEC-AUDIT"] --> VREG["REGRESSION"]
  VREG --> APPR["HUMAN-APPROVAL"] --> PSUM["PR-SUMMARY"] --> PPUSH["GIT-PUSH"] --> PPR["OPEN-DRAFT-PR"]
```

### Option 3 — Scoped Composite Stages + Unified Single-Operation Nodes *(Recommended)*

Top-level Orca graph keeps human-scale named stages (`PLAN`, `BUILD`, `VERIFY`, `PUBLISH`, …) alongside single-operation boundary nodes (`selector`, `Sandi`, `Human Approval`). `BUILD` stays an opaque writer stage with structured read-only progress; `VERIFY` expands internally into fixed-cardinality read-only sub-operations; blocking single-operation nodes eventually share the coordinator's native artifact and bounded-repair model (no synthetic `VERIFY` shim).

```mermaid
flowchart LR
  PLAN --> BUILD["BUILD (composite writer stage)"]
  BUILD --> SEL["Tool: Test selector"]
  BUILD --> SANDI["Tool: Sandi"]
  SEL -- "tests" --> VERIFY
  SANDI --> VERIFY
  subgraph VERIFY["VERIFY (composite read-only stage)"]
    direction LR
    VCHK["Checks + Lint (shared ChecksCache)"] --> VSCR["Screens / Human Look"] --> VAC["AC Audit"] --> VSPEC["Spec Audit + Mutations"] --> VREG["Regression"]
  end
  SANDI -. "native bounded repair edge (GIR-74)" .-> BUILD
  VERIFY -. "red edge" .-> BUILD
  VERIFY --> APPR["Human Approval"]
  APPR --> PUBLISH["PUBLISH (composite external-effect stage)"]
```

### Tradeoff Matrix

| Dimension | Option 1 (Current) | Option 2 (Flat Single-Op) | Option 3 (Composite + Single-Op) |
| --- | --- | --- | --- |
| **Pinned-run stability** | High; fixed core stages + `base_digest` cuts | Breaks on dynamic `1..N` batches & `0..K` fixes | High; dynamic loops stay inside `BUILD` |
| **Mutation guard (`git.clean!`)** | Strict across every node boundary | Broken if write/lint/commit split across nodes | Strict across every top-level & `VERIFY` sub-op |
| **State planes** | Split (`run.jsonl` vs `workflow_progress`) | Unified, but 3–5× leases/events/artifacts | Unified for boundary nodes; bounded internal state for `BUILD` |
| **Orca readability** | Clean (~8–14 rows), opaque inside `BUILD`/`VERIFY` | Severe clutter (25–40+ rows, exceeds `MAX_NODES=24`) | Clean default stage list + expandable stage detail |
| **Repair routing for tools** | Synthetic `VERIFY` attempt (`GateRepair`) | Native edges, complex recurrence across ~20 nodes | Native bounded repair edge to `BUILD` (`GIR-74`). **Status:** declared, bounded loops are validated and admitted (`GIR-74`), but the `GateRepair` shim is still in use (`gate.rb`, `schedule.rb`) and is not yet retired. |
| **Migration / runtime cost** | Zero today; growing shim tax in `GIR-73`/`74` | Full coordinator v2 rewrite + pinned-run migration | Incremental; preserves `execution-contract-v1.json` |

---

## Concrete Failure & Resume Traces (Grounded in `origin/main`)

### Trace 1: `BUILD` — Implement, Check, Self-Review, and Commit

**What `origin/main` actually does (`lib/giraffe/steps/build/`):**

- `Steps::Build` runs under one coordinator lease (`writer_node: "BUILD"`). `Coordinator#fail` explicitly forbids failing `BUILD` (`"BUILD failures do not grant another writer; keep the BUILD attempt open"`).
- **Plan batches (`Batches` → `Batch`):** Each unit gets key `build:<attempt>:<unit>` and Git trailer `Giraffe-Unit: build:<attempt>:<unit>`. On completion, `Batch#write` runs `autocorrect` (`config["lint"]` flanked by `guard_changed_paths!`), commits, checkpoints `runtime["build_commits"][key] = sha`, and resolves any kept interruption.
- **Self-review & fixes (`Rounds`):** Runs `context.read_only_checks`, calls `context.ask("review", ..., unit: "review-#{offset + round}")`, and if blocking findings or failed checks remain, runs `Batch("fix-#{offset + round}")` up to `max_fix_rounds` (`offset` advances past prior `fix-N` commits in `build_commits`).
- **Completion (`conclude`):** Writes `self_review` first, then `build_manifest`, then `context.finish`.

**Exact crash, review-failure, and resume behavior on `main`:**

| Failure Point | Safely Reused on Resume | Re-runs on Resume | Mechanism (`origin/main`) |
| --- | --- | --- | --- |
| **Mid-batch pause (`Parked` on questions or `MaxTurns`) with dirty worktree (`GIR-79`)** | Prior committed units (`build_commits`), prior `CallLedger` spend, and (with default `--keep-edits`) the recorded modified/untracked files passed as `interrupted_edits`. | The paused writer unit (with a fresh `CallLedger` key if answers changed or `--extra-turns` added a `turn_grants` entry). With `--discard-edits`, `Steps::Build::Discard` reverts only the recorded paths first. | `BuildInterruptions#open!`, `ResumeRecovery` (`runtime["build_recovery"]`), `Steps::Build::Recovery#call` (refuses unexpected/protected paths). |
| **Hard crash (`SIGKILL`) mid-writer before `Recovery#capture` runs** | Prior committed units and `CallLedger` reservations (cost is never lost). | Stops fail-closed (`git.clean!`) until a person inspects/cleans the unexplained dirty tree. | `Steps::Build::Recovery#call` only allows dirty paths matching an open `BuildInterruptions` entry at `HEAD`. |
| **Crash after `git.commit` of plan unit `u1`, before `build_commits` checkpoint** | The committed work in Git (`u1`) — **no second write or lint**. | `Batch#left_by_a_crash` finds the exact `Giraffe-Unit` trailer in `base_sha..HEAD`, calls `adopt(found)` to checkpoint `build_commits`, and continues to `u2`. | `Steps::Build::Batch#left_by_a_crash`, `exact_trailer?`, `adopt`. |
| **Review fails with blocking findings (or failed checks)** | All plan commits on the branch; completed review outputs in `CallLedger` (`calls`). | Only `Batch("fix-N")` + the next `read_only_checks` + `review` on the new `HEAD` (inside the same open `BUILD` attempt). Exhausting `max_fix_rounds` pauses with `BUILD` open; resuming grants 1 more round (`Rounds#rounds`). | `Steps::Build::Rounds`, `CallLedger` (`Model::Request#key` includes `head`), `Steps::Build#finish_interrupted_fix`, `pending_final_review`. |
| **Crash after `git.commit` of `fix-0`, before `build_commits` checkpoint** | The `fix-0` commit is already `HEAD`; `review-0` on the new `HEAD` gets a distinct `CallLedger` key (`head` changed). | `read_only_checks` + `review-0` on the new `HEAD`. *(Subtle edge in Option 1: if still blocking, `fix-0` adopts the existing `fix-0` trailer and leaves `HEAD` unchanged, so `round 1` skips duplicate review via `head == @reviewed&.candidate` and writes `fix-1`.)* | `Rounds#offset` reads `build_commits`; `Batch#left_by_a_crash` prevents double-committing `fix-0`. |
| **Crash between `read_only_checks` and `review`, or between `review` and `fix`** | Completed `review` output from `CallLedger` (when `head`, `unit`, and `answers` match). | `context.read_only_checks` runs again — `Rounds#examine` does **not** use `ChecksCache` (only `Steps::Verify` does). | `CallLedger#output` vs. uncached `StepContext#read_only_checks`. |
| **Crash after `put("self_review")`, before `put("build_manifest")` or `finish`** | All commits and the entire `self_review` artifact — **zero model calls**. | `Steps::Build#resume` verifies `git.head == candidate`, runs `read_only_checks` once to write `build_manifest` if missing, and calls `context.finish`. | `StepContext#attempted_artifact("self_review")`, `StepContext#put` replay check. |
| **Post-`VERIFY` failure (`VERIFY -> BUILD` red edge)** | All prior branch commits; prior `CallLedger` charges stay billed. | New `BUILD` attempt (`retire_outcomes` clears old outputs); `Batches` runs one `verification-fix` batch (plus `StillRed` if `HEAD` does not move and no new human answer arrived), then `Rounds`. | `Coordinator#fail`, `Batches#fix_verification`, `Steps::Build::StillRed`, `RunState.repair_input_count`. |

**How Options 1 / 2 / 3 compare on Trace 1:**
- **Option 1** already handles every crash window safely, at the cost of uncached `Rounds` checks and opaque internal progress in Orca.
- **Option 2** breaks `mutation_guard` if `write`/`lint`/`commit` split, and cannot statically pin `1..N` units + `0..K` fix rounds in `WorkflowChain`. Even if each commit-producing unit were a node, mid-writer pauses (`BuildInterruptions`, `Discard`) and `Giraffe-Unit` crash adoption would still be needed.
- **Option 3** keeps `BUILD` as one composite writer stage with its existing crash-safe unit/trailer/interruption machinery, shares `ChecksCache` with `VERIFY` on the same `candidate_sha`, and exposes read-only batch/round progress in Orca's stage detail view rather than spawning top-level nodes.

---

### Trace 2: Test Selector Feeding `VERIFY` and `Sandi` Blocking Progress (`GIR-72`)

**What `origin/main` actually does (`lib/giraffe/workflows/tool_node.rb`, `tool_selection.rb`, `tool_store.rb`, `tool_validation.rb`, `selection.rb`, `gate_repair.rb`, `lib/giraffe/steps/verify.rb`):**

1. **Recording:** Registered tools (`config["workflow_tools"]`, pinned at launch and checked by `ToolNode#verify_pin!`) execute under `Checks#run_tool` (OS Seatbelt sandbox when `sandbox_checks` is on; explicit `capability_unenforced` warning when off). Full JSON outputs are written atomically to `tool_outputs/<attempt_id>.json` with SHA-256 (`ToolStore.store`), inlined in `runtime["workflow_progress"][node_id]` only if `<= 16 KiB` (`MAX_INLINE_BYTES`). Large linked inputs (`> 32 KiB`, `MAX_ARG_BYTES`) travel as read-only `--<name>-file=<path>` (`ToolStore.with_input_args`).
2. **Validation (selector → test runner):** `ToolValidation#link!` currently allows links **only between tool nodes** (`source["kind"] == "tool"`). When a downstream tool node links to a `role: "selector"` tool:
   - `ToolNode#required_checks` runs `config["checks"] + config["lint"]` unconditionally first (blocking with `required_checks_failed`, `repairable: true`, on nonzero exit).
   - `ToolSelection#resolve` calls `Selection.judge` to verify upstream `status == "completed"`, matching `candidate_sha` and `subject`, non-empty array (`<= 500`), unique relative non-symlink paths inside `File.realpath(worktree)`, and non-empty reasons (`<= 300` chars).
   - Any defect yields a fail-closed code (`selection_empty`, `selection_invalid`, `selection_unavailable`, `selection_stale`) and runs the full test set instead. After running, `ToolNode#finish_selection` blocks on `zero_tests_run` (`repairable: true`) if `ran` is empty.
3. **Blocking progress (`Sandi`):** `scripts/sandi_tool.rb` runs `bundle exec sandi` (exit status sets `pass`) and emits `{"pass", "counts", "regressed", "excerpt"}`. When `pass != true`, `ToolNode#block_on_report` records bounded `evidence` (`ToolStore.compact_evidence`) and raises `ToolBlocked(repairable: true)`. `Gate#tool` saves the failed record and calls `GateRepair.route?`, which checkpoints `verification_feedback` + `pending_gate_repair` and calls `Coordinator#fail_tool_gate` — opening a **synthetic `VERIFY` attempt**, writing a `verification` artifact with `tool_gate`, and emitting a `VERIFY -> BUILD` red edge. (`GateRepair.recover!` finishes an interrupted repair before `Schedule#next_attempt` can dispatch ordinary `VERIFY`.)
4. **Invalidation when the candidate changes:** `Progress#subject(node)` digests `[base_digest, node_id, last_completed_prereqs, candidate_sha, tool_pin]` where `tool_pin` hashes tool version and each linked upstream node's `attempt_id`, `subject`, and `outputs_sha256`. A new `BUILD` commit changes `last_completed("BUILD")` and `candidate_sha`, so `Progress#current(node)` returns `nil`: prior `Sandi`, selector, and test-runner attempts become `"superseded"` in history (`ToolStore.compact_history`), `Selection.judge` rejects any stale output with `selection_stale`, and every node re-runs on the new candidate.

**Two concrete Option 1 cracks visible on `main`:**
- **Dual state plane:** `Sandi` cannot emit a repair edge itself; `GateRepair` + `fail_tool_gate` must synthesize a `VERIFY` failure, which also makes Orca's `loops(run)` (`plugins/giraffe/panel/model.mjs`) report a `VERIFY` failure loop.
- **Coarse `VERIFY` cannot consume a selector and duplicates required checks:** `Steps::Verify` (still a `Harness` mixin) has no typed input port for a selector node, and `ToolNode#required_checks` calls `context.read_only_checks` directly rather than `ChecksCache`, so a `selector -> test_runner` pair before `VERIFY` runs `checks + lint` once inside `ToolNode` and a **second time** inside `VERIFY` on the same `candidate_sha`.

**How Options 1 / 2 / 3 compare on Trace 2:**
- **Option 1:** Selector and `Sandi` work safely today, but pay the synthetic-`VERIFY` shim and duplicate required-check execution.
- **Option 2:** Unifies `Sandi`, selector, and all `VERIFY` sub-checks into one coordinator graph with native edges, at the cost of exposing 6–8 verification nodes in Orca's default graph and rewriting `execution-contract-v1.json`.
- **Option 3:** Keeps `Test selector` and `Sandi` as single-operation nodes, gives blocking tool nodes a native coordinator repair edge to `BUILD` (retiring `fail_tool_gate` in `GIR-74`), shares `ChecksCache` across `ToolNode` and `VERIFY`, and decomposes `VERIFY` internally into fixed read-only sub-operations (`checks`, `screens`, `ac_audit`, `spec_audit`, `regression`) so `VERIFY`'s test-execution sub-operation can bind directly to a validated selector output while keeping Orca's default graph to one collapsible `Verify` stage.

---

### Trace 3: Inserting `Human Approval` Before `PUBLISH` (`GIR-47`)

**What `origin/main` actually does (`lib/giraffe/workflows/edit.rb`, `revision.rb`, `approval.rb`, `steps/publish.rb`, `controller/request.rb`):**

1. **What a person approves:** When `VERIFY` completes, `Schedule#prepare("PUBLISH")` runs `Gate#execute` → `Gate#wait_for_person`, parking the run (`status: "waiting_for_answers"`) with `GateView#to_h`: exact `candidate_sha`, `diff_summary` (`git diff --shortstat`), and `verification_sha256` (`content_sha256` of the current `verification` artifact). `RunState.answer` rejects approval questions; only `Workflows::Approval#accept!` (which checks `Progress#current(node)` and `verify_head!` on a clean worktree) or `request_changes!` (which sets `status: "changes_requested"` and keeps `PUBLISH` blocked) can decide it.
2. **What happens after a live workflow edit:**
   - `Workflows::Edit.propose` is a dry run (`enforced: false`) validated by `Catalog#refusal` against `Workflows::Edit.live_view` under `coordinator.with_admission_lock` (never the harness writer lock, so edits succeed while `BUILD` or `VERIFY` runs).
   - `Workflows::Revision.confirm!` takes `with_admission_lock` and `store.append_state_after_read`, verifies `expected_revision` and `WorkflowChain.build`, and appends revision `N+1` with `workflow_revision` (`id`, `parent_revision_id`, `actor`, `request_id`, `insertion_point`, `run_id`).
   - Crucially, `base_digest` stays pinned to revision 1's digest (`WorkflowChain.verify_insertion!`, `Progress#base_digest`), so **earlier gates keep their `subject` and never re-run**. `RunState.adopt_workflow_edit` ensures a running harness never clobbers the live revision, and `Coordinator#start("PUBLISH")` calls `Workflows::Admission.check!` under the same lock so `PUBLISH` cannot slip past the gate.
3. **What happens after a candidate edit (repair):** If the person chooses `request_changes!` or a later gate sends work back to `BUILD`, the new `BUILD` + `VERIFY` attempts change `last_completed("VERIFY")` and `candidate_sha`. `Progress#subject` changes, marking the prior approval `"superseded"` in history and forcing a fresh approval on the new candidate and `verification_sha256`.
4. **How retries avoid opening a second PR (four distinct crash windows):**
   - *Controller command retry (`confirm_edit` / `approve` / `resume`):* `Giraffe::Request#once` (`lib/giraffe/controller/request.rb`) locks and `fsync`s `.requests/<sha256(request_id)>` before side effects, replays `"accepted"` receipts, and stops on interrupted claims; `Revision.revise` also deduplicates `request_id` in the revision chain.
   - *Crash inside `PUBLISH` after `gh pr create`, before `put("publish_manifest")`:* `Steps::Publish#open_draft` calls `GitHubPrCi#publish` (`scripts/github_pr_ci.rb`), which queries `repos/<repo>/pulls?state=open&head=<owner>:<branch>` first and **adopts** the existing open PR (`action = "adopted"`, erroring if `> 1`) instead of creating a second one, then validates `candidate_sha`, `base_ref`, `head_ref`, and `is_draft`.
   - *Crash inside `PUBLISH` after `put("publish_manifest")`, before `coordinator.complete`:* `Steps::Publish#draft_number` finds `attempted_artifact("publish_manifest")` and calls `Steps::Publish::Recovery#confirm!` (`reconcile_pr`, read-only) to verify the PR is still open, draft, and on `candidate`, then finishes without pushing or creating again (`PullRequestSummary.generate` is also memoized in `CallLedger`).
   - *Crash mid-`coordinator.complete` (result manifest persisted, events partial):* `Harness#replayed_projection` invokes `Replay#replay_publish` → `Steps::Publish#call(context, replay: true)`, which re-runs read-only `Recovery#confirm!` and commits only the missing events.

**How Options 1 / 2 / 3 compare on Trace 3:**
- **Option 1** already implements `Human Approval` as a single-operation node before `PUBLISH`; its only minor limit is that `PullRequestSummary.generate` runs inside `PUBLISH` *after* approval (so the human approves the commit/diff/verification rather than the drafted PR prose).
- **Option 2** splits `PR-SUMMARY`, `GIT-PUSH`, and `OPEN-DRAFT-PR` into three nodes, adding coordinator traffic without removing `GitHubPrCi#publish` adoption or `Publish::Recovery` (the HTTP-to-journal crash window still sits inside `OPEN-DRAFT-PR`).
- **Option 3** keeps `Human Approval` as a first-class single-operation node and keeps `PUBLISH` as one composite external-effect stage (only splitting `draft_pr_summary` if a future workflow explicitly requires human approval of PR body prose before push).

---

## Determinism, Pinned Runs, Orca Presentation, and Complexity Cost

- **Deterministic transitions:** Under Option 3, the Ruby coordinator and harness remain the sole transition authority. Models produce schema-validated artifacts (`Model#keep`); they never choose edges, bypass `Admission.check!`, or weaken `required_checks`.
- **Preserving pinned runs:** `Workflows::Contract.compatible?` already supports multiple historical contract signatures (`SIGNATURE`, `PRE_TOOL_SIGNATURE`, `PRE_DELIVERY_SIGNATURE`), and `WorkflowChain` validates revision chains against `base_digest`. Any future Option 3 evolution (native tool repair edges, `VERIFY` sub-operation projection) must bump `Contract::SIGNATURE` additively while continuing to read and replay v1 snapshots unchanged.
- **Readable graph in Orca:** `plugins/giraffe/panel/view.mjs` renders a single vertical dependency rail grouped into 6 buckets (`Done`, `Failed`, `Running now`, `Pending`, `Out of this run's scope`, `Skipped`) with SVG lanes (`connect`). Keeping `BUILD`, `VERIFY`, and `PUBLISH` as single top-level stage rows—and rendering sub-operations inside `detail(node, state)` on click—keeps default runs to 8–14 nodes instead of 25–40+.
- **Honest complexity cost of Option 3:**
  1. *Two-level mental model:* Engineers must maintain a clear rule (above) for what is a top-level node vs. a stage-internal sub-operation; otherwise every new feature invites debate.
  2. *Unifying the dual state plane (`workflow_progress` vs. `run.jsonl`):* Retiring `GateRepair` and `Coordinator#fail_tool_gate` requires extending coordinator event/artifact validation so added single-operation nodes can record native attempts and bounded repair edges without breaking v1 replay.
  3. *Composite rollup projection:* If `VERIFY` exposes sub-operations to Orca, `GraphView` / `NodeView` must project both stage-level status and child sub-operation status cleanly so a partial failure or human pause (`ask_a_person_to_look`) is immediately obvious without duplicating rows on the main rail.

---

## Smallest Follow-Up Experiment & Roadmap Implications

### Smallest Follow-Up Experiment (Before Any Coordinator Schema Change)

Extract `Steps::Verify` from a `Harness` mixin (`module Steps::Verify`) into a `Steps::Verify` step class (`Steps.for("VERIFY")`) structured around five explicit read-only phase objects (`Checks`, `Screens`, `AcAudit`, `SpecAudit`, `Regression`), and share `ChecksCache` between `ToolNode#required_checks` and `Steps::Verify`:

- **Validates Option 3 cheaply:** Proves whether fixed-cardinality read-only sub-operations inside `VERIFY` simplify caching, selector binding, and inspector visibility without touching `execution-contract-v1.json`, `coordinator-policy-v1.json`, or `BUILD`.
- **Reversible and bounded:** Zero journal migration, zero change to pinned runs, immediate payoff (eliminates duplicate `checks + lint` execution when a `selector -> test_runner` pair precedes `VERIFY`).

### Implications for Active & Upcoming Work

- **`GIR-72` (Registered tool nodes — merged):** Confirmed as the right granularity. Tool nodes already enforce the exact single-operation bar (typed inputs/outputs, capability sandbox, `ToolStore` SHA-256 blobs, `Progress#tool_pin` invalidation). Two concrete cleanups carry forward: share `ChecksCache` with `VERIFY`, and retire `GateRepair` / `Coordinator#fail_tool_gate` when `GIR-74` adds native repair edges.
- **`GIR-73` (Customizing existing nodes — active):** Keep customization anchored to named stages (`settings[stage]`) and, once `VERIFY` is structured into phase objects, allow read-only phase tuning (e.g., model/budget/prompt for `ac_audit` vs. `spec_audit`, or binding a selector to test execution) without exposing `BUILD`'s internal writer batches or weakening mandatory checks/`mutation_guard`.
- **`GIR-74` (General graph editing & bounded repair loops — next):**
  - Promote single-operation added nodes (`approval`, `question`, `check`, `review`, `tool`) into the coordinator's native attempt and bounded-repair-edge model so blocking gates (`Sandi`, `check`, `review`) route back to `BUILD` directly with recurrence tracking—eliminating the `GateRepair` synthetic-`VERIFY` shim and the dual state plane.
  - Keep graph edits targeting stage/node boundaries (`before`/`after` cuts with `WorkflowChain` + `base_digest` preservation) and keep every bounded repair edge targeting the sole writer stage (`BUILD`), never a sub-operation inside `BUILD`.
