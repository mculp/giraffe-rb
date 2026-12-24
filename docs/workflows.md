# Workflow Studio

A workflow is a reusable definition for **one Linear issue**. Choose where
Giraffe should stop, tune how it handles individual steps, and add requirements
at specific points. The Ruby harness resolves the graph when you review a run.
A model can produce work and evidence. Giraffe decides which step may run next.

## Try a human gate

1. Open [Giraffe in Orca](orca.md) and select **New run → Workflow Studio**.
   To experiment without a repository or model, use [Preview](orca.md#try-it-offline).
2. Choose **Duplicate workflow** beside the workflow name. Name your copy
   `Draft with sign-off`, keep **Draft PR** as the ending, and apply the settings.
3. Choose the **+** beside **Publish**, then **Human approval**. Ask
   “Have you reviewed this commit and approved opening a draft PR?” Add the node.
4. For a second check, insert **Repository check** before **Publish** and choose
   one of the trusted checks. Open the approval node, select the check under
   **Wait for**, and apply. The check must now pass before Giraffe asks for approval.
5. **Save workflow → Use for new run** returns to the issue. Expand the workflow
   on **Review run** to inspect the steps, inherited versions and overrides.
   **Start run** begins execution. A real run can spend model budget.

![A repository check feeding an approval before Publish](orca-studio.png)

At the gate, inspect the candidate, choose **Review approval → Approve step**,
then **Resume**. To withhold approval, leave the run waiting or cancel it.
Answers, retries and template edits cannot grant approval. If verification sends
work back to Build, gates on the changed candidate must run again. The inspector
retains superseded attempts.

## Choose the ending

| Stop after | Completed work | Run status |
| --- | --- | --- |
| Plan only | Triage, Worktree, Reproduce and Plan, and Investigate when the workflow asks for it. No Build or publication. | `planned` |
| Local verification | The above, then Build and Verify. The candidate stays in its worktree. | `verified` |
| Draft PR | The verified candidate is pushed and a draft PR is opened. | `draft_pr` |
| Deliver through CI and review | The above, then CI Watch, Bot Feedback, Validate, Review App, Desc Sync and Done on the same graph. | `delivered` |

**Deliver through CI and review** is the default. The runner advances automatically
after Publish and marks the run delivered when Done passes. Use the built-in
**Draft PR** preset to end as soon as the draft opens; it is not offered when the
repository workflow removes or skips Publish. A repository that pins an
earlier ending limits which endings its derived workflows can use.

A failed verification follows the existing repair path back to Build. Local
verification ends **only after a successful Verify**. Review inside Build is
Build evidence. The retired standalone SELF-REVIEW node stays retired and
appears in no pending or outside list.

### Research before the plan

By default Plan researches the repository itself, and Investigate is skipped with
the reason "PLAN researches the repository itself". It makes no model call. The
step stays in the graph and can be turned on. Its three calls then read the
ticket, the prior art and the codebase separately, and Plan receives their report.

Investigate runs when any of these is true:

| Opt in with | Where |
| --- | --- |
| `"settings": {"INVESTIGATE": {"enabled": true}}` | A repository, project or personal workflow. In the editor, select Investigate and set **Run this step** to On. |
| Any other option on Investigate: `prompt`, `model` or `budget` | The same places. **Adopt PR** opts in this way. |
| The built-in **Deep Investigate** workflow (`giraffe-deep-investigate`) | Choose it at launch, or extend it. It ends where the repository workflow ends, and drops the step if that workflow does. |
| `"models": {"investigate": "haiku"}` | The configuration file. It applies to every workflow in the repository. |
| A node with `"before": "INVESTIGATE"` | Any workflow. |

- `"enabled": false` declines the step whatever else in that workflow or the
  configuration asks for it. It is a default, not a lock: a workflow built on it,
  including **Deep Investigate** and **Adopt PR**, can still set `true`. A workflow
  cannot set `false` when a saved parent workflow runs the step.
- To keep the step off in every workflow, list Investigate in the repository
  workflow's `removed`, or in its `skips` with your own reason. Nothing overrides
  that.
- Children inherit the choice to run Investigate. They do not inherit the default
  skip, so a child can opt in when its parent did not.
- An edge that names Investigate does not opt in. A skipped step passes its
  prerequisites on to the steps after it.
- `scope choose` and `scope waive` answer a question Investigate asked, so they
  need the step to run. Without it, Triage and Plan ask for missing decisions and
  take plain-text answers.

The choice is compiled into the plan as an ordinary `skips` entry, and the plan is
pinned at launch. A run started before this default existed has no such entry, so
it still runs Investigate when it resumes. A client that compiles workflows itself
reads the entry to add from `default_skips` in the catalog. Its `requested` is true
when `models.investigate` asks for the step; only `"enabled": false` adds it then.

### Step states

The graph shows six groups:

- **Done**: the step recorded a passing result.
- **Failed**: the step recorded a failure.
- **Running**: the step has an open attempt.
- **Pending**: the runner will start the step when its dependencies are satisfied.
- **Out of scope**: this run's ending does not include it. The reason is shown.
- **Skipped**: a conditional step was deliberately not started. The reason and
  rule are shown. Skips are recorded in run state, never as a passing attempt.

Validate is skipped with "no proof command named" unless
`config["proof_command"]` (an argv array) or a named check supplies one.
Review App is skipped with "ui not required" or "review-app not configured"
unless PLAN marked the ticket UI and the repository's deploy policy
(`config["review_app_command"]` or an enabled review-app service) allows it.
A skipped step never reaches the outside world. Its skip is recorded against
the candidate commit and is re-evaluated when the head changes.

### Evidence, red CI and reruns

Every post-publication result records the candidate head it covers. Before any
outside effect the harness reads the PR back and refuses to act if it is closed,
has another identity or a different head. It records the mismatch (expected
head, live head, reason), shows it in the run view and stops for inspection.

Failing CI, bot feedback, validation or review app checks return to Build. The loop and
its failing evidence stay visible. A new candidate that passes Verify and
Publish invalidates the earlier head's results, which show as stale and cannot
satisfy Done. Post-publication steps then run again on the new head. History is
append-only.

If GitHub publishes new CI results or bot feedback while the run is finishing,
Done asks the runner to refresh the affected gate on the same candidate.

When a run stops after Bot Feedback queued findings and before Build started on
them, resume reads the threads from GitHub first. If none of those findings is
still open, Bot Feedback runs again on the same candidate instead of Build. If
one is still open, or GitHub cannot be read, Build repairs them as before.

After an interruption, resume reads the PR back with no effects, then repeats
only the saved command. A rerun or replay cannot duplicate a deployment, a
reply or a PR description edit. Bot Feedback judges automated comments against
the candidate and examines the repair diff before marking a previous finding
fixed. It replies to fixed automated findings. Open automated inline threads
still need to satisfy GitHub's thread gate before Done. Description Sync compares
the candidate diff with the last published summary and changes only the text
between Giraffe's summary markers. Leave reviewer notes outside those markers.

The repository's `review_app_command` must honour `GIRAFFE_IDEMPOTENCY_KEY`.
For deployment, it prints a JSON object with the deployment details and optional
`scenarios` with `name`, `status` (`passed` or `failed`) and an optional `reason`.
A nonzero deployment exit or a failed scenario returns to Build. If
`review_app_seed` is set, Review App asks for `yes` with the exact script bytes
and SHA-256 before deploying or seeding that candidate. Deployment and seeding
run with the same environment allowlist as repository checks, plus their
Giraffe deployment variables.

When the repository has a review app and the ticket changes what people see, Plan
must write one to eight browser scenarios into its test plan. After the deployment
and any seed, Review App runs the same command once more with
`GIRAFFE_ACTION=scenarios`:

| Variable | Value |
| --- | --- |
| `GIRAFFE_SCENARIOS` | A JSON array of scenarios, each with `id`, `name`, `outcome_ids`, `steps` and `expected` |
| `GIRAFFE_DEPLOYMENT` | The JSON object the deployment printed |

The command prints `{"scenarios": [{"id": "B1", "status": "passed"}]}`, with a
`reason` for each `failed` one. A failed scenario returns to Build. If a planned
scenario has no result, or the command exits nonzero or prints something else, the
run stops for a person, because changing the code would not fix it. A passed
scenario counts as proof for its `outcome_ids` when Description Sync attaches proof.
Plans saved before scenarios existed run none.

Giraffe saves its intent before a deployment (or seed) and its result after, so
a process that dies in between runs the command again with the same key. The
command must answer a key it has seen with the deployment it already made
(or, for a seed, do nothing further), and not create a second one. Without
that guarantee Giraffe cannot rule out a duplicate deployment after a crash.

Keep feature acceptance criteria in the issue. Choose **Draft PR** as the
workflow ending and set `pr_base` in the project configuration. If the issue
requires an existing PR as proof that the feature works, Verify can stop
before Publish has a chance to create it. Check the recorded PR and its head
commit after Publish.

## Configure nodes

Select a core step to inspect its dependencies and authority. Model-backed
steps accept additional instructions, a configured model and a lower per-call
budget. These options apply to model calls within that step. The total run
budget, built-in prompts, output schemas, required evidence and tool permissions
still apply. Only Build writes the candidate. Only Publish can publish.

If Verify requests a repair, every gate before Build runs again for that
repair. A previous approval stays in the history as superseded. A successful
Verify leaves the decision that permitted the build intact. If the repair
leaves the failed commit unchanged, repeating the same answer at a reopened
gate still leaves Build waiting for new evidence.

| Added node | Where it can go | What it does |
| --- | --- | --- |
| Human approval | Before any included stage | Waits for an explicit decision tied to its prerequisites and, after Build, the candidate commit. |
| Ask a question | Before any included stage | Waits for text. Later model calls receive the answer. |
| Repository check | Before Reproduce, Plan, Build, Verify or Publish | Runs one trusted command under the project's check policy. A nonzero exit pauses the run. |
| Independent review | Before Verify or Publish | Performs a read-only review of the candidate. Blocking findings pause the run. The inspector shows the count and up to three matching files from the diff. Review prose stays private. |
| Registered tool | Before Verify or Publish | Runs a tool registered in the repository's trusted configuration. The panel chooses the label and fills declared inputs only. See [Registered tool nodes](#registered-tool-nodes). |
| Custom step | Before any included stage except Triage and Investigate | Runs a read-only model step with your instructions and records its summary. |
| Risk assessment (`risk`) | Before Done | Posts one comment and one `pr-risk:` label that tell the reviewer how risky the pull request is and where to look first. Both are replaced when the diff changes. Advice only: a failure is a warning. |
| Implementation notes (`notes`) | Before Done | Writes what the change does and the decisions behind it to the store named by [`context_writer`](running.md#implementation-notes), which must be set. A failure is a warning. |

Use **Wait for** to connect added nodes at the same insertion point. Nodes
without a connection share the core step's prerequisites. Every branch must
finish before the core step can start. The current harness executes eligible
nodes one at a time, in a stable order. Undeclared cycles, missing links, unknown
commands and illegal placements are rejected. Move a dependent node or clear its
link before moving its prerequisite. Removing a node clears its local links.

The coordinator records every run of an added node as an attempt, the same way it
records a core stage. A result stops counting when anything the node waits for runs
again: the core stages before it, the added nodes it waits for, and any edge you
drew. After Build it also belongs to one candidate commit. A new Build closes any
attempt that is still open.

### Add a node type

A node type is one class in `lib/giraffe/workflows/node_types/`. The file is all it
takes. Validation, placement, the catalog, repair edges, staleness and execution ask
the class, and `lib/giraffe/workflows/node_type.rb` lists the questions with their
default answers. A type must define `kind`, `label`, `can` and `call(gate)`:

```ruby
class Changelog
  include NodeType

  def kind = "changelog"
  def label = "Changelog"
  def can = "Checks that the change has a changelog entry."
  def placement = %w[PUBLISH]
  def blocking? = true
  def call(gate) = gate.explained { listed?(gate) ? "Entry found" : gate.fail_gate("No changelog entry") }
end
```

- `gate.context` is the same `StepContext` a core stage gets. `gate.keep(fields)`
  adds to the attempt's record, and `gate.previous` is the last completed record.
- `blocking?` lets a declared loop send a failure back to Build. `advisory?` records
  the failure as a warning and carries on. `person?` marks a node a person decides.
- Raise `version` when a run already under way could not safely continue with the new
  behavior. A run pins the versions of the types it uses, so only those runs refuse.

### Edit the graph

Beyond added nodes, a workflow may reshape the core graph. The editor shows the
prerequisites each edit adds, removes or changes before you save.

- **Edges.** `edges` is a list of `{from, to}` pairs between stages that are in
  the workflow. An edge only adds a prerequisite to `to`, so it can fan out into
  parallel branches and join them again. A self-connection, an unknown or removed
  stage, a duplicate and any connection that forms an undeclared cycle are rejected.
- **Removed stages.** `removed` drops any stage except `DONE`, which ends
  delivery, and the one the workflow ends at. Its prerequisites pass to its dependents. A removal past the ending
  has no effect until the ending moves past it. A stage with nodes placed
  before it must have them moved first. To remove the ending, choose another ending.
- **Skips.** `skips` is a list of `{node, reason}`. The stage stays in the graph
  and is stepped over, and the reason (one line, up to 200 characters) is
  required. Each stage may be skipped once, except `DONE` and the ending. The reason appears
  in the run history.
- **Dropped requirements.** A stage reads what earlier stages produce, and some
  of it must pass (for example, `DONE` requires a passing verification, CI result
  and bot feedback). Once every stage that produces an input is removed or
  skipped, the stages that read it no longer require it, and `DONE` stops
  checking live CI or bot feedback on GitHub for a removed `CI-WATCH` or
  `BOT-FEEDBACK`. The editor lists each dropped requirement before you save.
  Steps still read their inputs, so removing a stage whose output a kept stage
  needs (for example `PLAN` before `BUILD`, or `PUBLISH` before `DONE`) saves
  but stops the run at that stage. Every stage must still reach the ending, so
  an unreachable stage is rejected.

### Bounded repair loops

A cycle is legal only as a declared loop. `loops` is a list of
`{trigger, target, exit, retries}`:

| Field | Rule |
| --- | --- |
| `trigger` | A stage after `BUILD` that is in the workflow and can reach the ending. Not `BUILD` or `DONE`. One loop per trigger. |
| `target` | Always `BUILD`. |
| `exit` | One of a closed set of named conditions: `trigger_passes` (the trigger already passed on the current candidate), `checks_pass` (required checks/trigger passed on the current candidate), `no_open_findings` (zero open findings remain), `approval_granted` (a human approval at or after the trigger is recorded for the current candidate). Free text is rejected. The coordinator evaluates the condition against run and journal state when the trigger fails: if it holds, the loop has ended and the repair edge is refused; otherwise the run returns to Build while budget remains. |
| `retries` | A whole number above zero. Zero, negative, missing and non-numeric budgets are rejected. |

When the trigger fails, the run returns to Build. A new candidate gets fresh
results from every stage after Build. Results for the earlier candidate stay in
the history, marked superseded, and never count for the new one. Each retry is
recorded with its reason. Once the budget is spent, the loop cannot repeat and
the run stops for inspection.

### Inherited locks and launch-time validation

Stages, edges, loops and settings inherited from a parent are locked. A child can
add requirements or tighten limits. It cannot delete, bypass, loosen or raise
those it inherits. Launch does not trust the editor: it runs the same graph
validation (`Validation#graph!`) on the pinned snapshot, and refuses a stored
workflow the editor would reject, even when its digest is intact. Nothing starts
until it passes. The shared fixtures in `tests/workflows_graph_parity_test.rb` run
every valid and invalid graph through both paths and require the same verdict.
A run keeps the version it launched with. A later save affects only later launches.

A custom check is additional to the normal Build and Verify checks. Keep those
mandatory checks in `checks`. The panel can choose a configured label and
cannot supply executables, shell text, credentials or a working directory.

### Customize existing nodes

Each core stage declares what a workflow may vary (`instructions`, `input`, `tool`,
`validation_rule`, `output_format`, `extra_evidence`), along with its limits and
inheritance merge rule (`concat`, `union`, `or`, `pin`, `cap`). Workflow Studio reads
those declarations directly from the catalog and renders every customizable step through
one generic editor: effective value and origin across `default`, `repository`, `project`,
and `personal` scopes, a live diff against inherited behavior, configuration reuse, and
per-option or full reset.

Required engine policy, permissions, and completion evidence stay under engine control.
Child workflows can only add or tighten inherited requirements; incompatible inputs,
unregistered or write-capable tools on read-only steps, invalid overrides, or attempts to
weaken an inherited option are rejected before launch with the offending node and option
named. For example:

- **Plan (`PLAN`)** declares `required_sections` (e.g. `Migration` and `Rollback`),
  `output_format`, and read-only registered `tools`. Missing required sections record an
  unmet requirement and block advancement without bypassing the engine's plan contract.
- **Desc Sync (`DESC-SYNC`)** declares `attach_proof`, `evidence_sources` (earlier-step
  `verification`, `validation`, `browser_review` inputs), `proof_format` (`bullets` or
  `checklist`), and read-only registered `tools`. Proof is bound strictly to the current
  PR head (stale head evidence is ignored and named), criteria without proof are marked
  `**MISSING PROOF**`, `bin/giraffe preview_proof <run>` previews the section without
  editing the PR, human edits to itemized lines survive refreshes, and replays never
  duplicate the external PR edit.

Launch pins the effective settings and used declarations inside the workflow snapshot
digest so a resumed run stays on the reviewed version. Every attempt records its
definition ID/digest, effective settings digest, input evidence digests, and a bounded
list of met/unmet requirements inspectable in Orca.

For the architectural decision on when an operation is a graph node versus part
of a named stage, see [Workflow Node Granularity (ADR)](adr-node-granularity.md).

## Repository, project and personal choices

The **workflow name** opens the library. Use **Duplicate workflow** for an
independent copy or **Build on this workflow** to keep parent requirements.
A project can inherit a repository template. A personal template can inherit
either. Inherited steps are locked. Instructions accumulate, a pinned model
stays pinned and a budget can only decrease. A child may end earlier. It
cannot extend past its parent or remove a requirement on the path it executes.

The trusted configuration's `workflow` is the root for every template. Put
mandatory repository gates there. Other templates are opt-in and stored
locally, keyed by checkout and GitHub repository under `runs_dir/.workflows`.
Scopes express inheritance. They do not grant permissions, synchronize between
people, or automatically match a Linear project. Choose the template for the
issue or set a personal default in **New run**. The CLI uses the repository
root unless passed `--workflow ID`.

Workflows can also be files. Put `*.yml`, `*.yaml` or `*.json` templates in a `workflows/` directory beside the
configuration, such as `.giraffe/workflows/`, or beside a pack it [extends](running.md#sharing-configuration-with-extends).
`id` defaults to the file name, `scope` to `repository` and `parent` to `default`, so a file can be as short as:

```yaml
name: Plan only
finish: PLAN
```

A repository file replaces a pack file with the same ID, and either replaces a saved template. File-backed workflows
are read-only; editing one in the panel starts a copy. Symlinks, YAML aliases, files over 64 KB, built-in IDs and two
files with one ID in a directory are refused. `giraffe doctor` checks them.

Changes stay in the editor until **Save workflow**. Undo and redo operate on
the draft. A successful save increments its version and revalidates descendants.
Concurrent edits return a conflict. Reload and keep the draft as a copy to
avoid overwriting another editor's work. Each repository can store 32 templates.
Each effective definition permits 24 additional nodes, up to 48 KiB total.
The panel also limits the size of the expanded library.

Adding a check or model to the trusted catalog leaves the controls for
earlier runs available. Removing a previously configured option or changing
its command disables those controls. An existing run keeps its pinned copy.

## Registered tool nodes

A tool node runs a repository's own tool and hands its named outputs to later
nodes. Registration happens only in the repository's trusted configuration
or a pack it extends, under `workflow_tools`, and is scoped to that repository. A panel, a personal
template or a model cannot register a tool. They can only add a node that names
an already registered label and fill that tool's declared inputs. A node can
never carry a command, shell text, environment or working directory, and a
workflow naming an unregistered tool is rejected.

Each entry has exactly these keys:

| Key | Meaning |
| --- | --- |
| `version` | Non-empty string, pinned at launch. |
| `argv` | The fixed command, as an array of strings. |
| `inputs` | Unique names the panel may configure or link. |
| `outputs` | Unique names later nodes may link to. Linking an undeclared output is rejected. |
| `capabilities` | `network` and `writes`, each true or false. |
| `limits` | `timeout_seconds` and `max_output_bytes`, positive integers. A tool that exceeds a limit is stopped and reported as a failure. Undeclared `network` and `writes` capabilities are enforced by the check sandbox, which needs `sandbox_checks` and macOS Seatbelt (including explicit denial on temporary worktrees when `writes: false`); without it only the read-only worktree guard applies to writes and network access is not restricted. When `sandbox_checks` is off and a tool declares `network: false` or `writes: false`, the tool still runs, and its evidence and report carry a visible `capability_unenforced` warning. When `sandbox_checks` is on and no sandbox is available, the tool is refused. |
| `role` *(optional)* | `selector`, `test_runner`, `check`, or `tool`. Only a `selector` feeds test selections with fail-closed fallback; non-selector outputs (such as Sandi `counts`) pass through as structured JSON values and fail closed if unavailable or stale. |

Full tool outputs are stored per attempt under `tool_outputs/` with SHA-256 verification so large reports stay within the run state journal's size budget. Small linked or literal inputs are passed as `--<name>=<value>`; values larger than 32 KiB are written to a read-only temporary file and passed as `--<name>-file=<path>` so large linked reports do not hit OS argument-size limits. Launch pins the full registered tool entry (version, argv, inputs, outputs, capabilities, limits and optional role). If the registered entry differs afterward, the node fails with `tool_changed` rather than using the different tool.

### Selecting tests

Link a selector's output to a test node's input to narrow what that node runs.
The inspector shows what was selected and why, and separately what actually ran.
Required checks (`checks` and `lint`) always run, whatever the selector chose,
including a selection that names none of them, and also when the selection
falls back to the full set. A failing required check stops the node. A test
node with no linked selection runs its full set and records no required checks
of its own, because the pipeline runs them for the candidate regardless.

A selection is used only when it is complete, valid and fresh. Otherwise the
node fails closed and runs the full configured test set, and the record states
the situation and the action taken. The count of tests run is never silently
zero, and none of these cases is reported as a plain success.

| Case | Code | Safe behavior |
| --- | --- | --- |
| Empty | `selection_empty` | The selector chose nothing. The full test set runs. |
| Invalid | `selection_invalid` | The output is malformed, or names a test the candidate lacks or a path outside it. The full test set runs. |
| Unavailable | `selection_unavailable` | The selector did not complete or is not registered. The full test set runs. |
| Stale | `selection_stale` | The selection was made for a different candidate. It is not applied. The full test set runs. |

A selection is stale after any change to the candidate commit. After a repair
changes the candidate, the selector and its dependent tests run again and the
new results replace the earlier ones. If the full test set cannot run either,
for example because the test tool itself is unavailable, the run stops with the
stated reason.

To use a local Auspecs install as the selector, see [Select tests with Auspecs](auspecs.md).

#### Fast test evidence for Build review

The independent reviewer inside Build receives the results of `checks` before
the post-Build selector and test runner execute. For a large suite, put a fast
changed-test command in `checks` alongside your other required checks. Keep the
selector and its linked test runner after Build and before Verify. The reviewer
then sees the changed tests run on the candidate, while the later runner handles
the wider selection or the full-suite fallback. A linked runner still repeats
the required checks, so keep the changed-test command small.

Use a trusted repository script that compares the candidate against the run's
base, includes added and modified test files, and fails if any of those tests
fail. Let it report an empty match explicitly when no test files changed. If it
cannot establish the base, fail the check so it cannot be mistaken for an empty
match. For example:

| Repository | Example entry in `checks` | What the script runs |
| --- | --- | --- |
| Ruby with Minitest | `["bash", "scripts/check-changed-ruby-tests"]` | For each added or modified `*_test.rb`, run the repository's normal Minitest invocation, such as `bundle exec ruby -Ilib -Itest "$path"`. |
| Node with its built-in test runner | `["bash", "scripts/check-changed-node-tests"]` | Run `node --test "$path"` for each added or modified test file using the repository's test naming rules. |

## Sandi as a registered tool

`scripts/sandi_tool.rb` registers Sandi as a reusable blocking node. It runs the
same argv as the required Sandi check (`bundle exec sandi` with the same
environment), so the verdict is Sandi's own exit status. Existing repositories
that list Sandi under `checks` and `workflow_checks` need no change and block
exactly as before; this entry is optional and does not replace them. Merge it
into the repository's own configuration (not `docs/giraffe-local.json`):

```json
{
  "workflow_tools": {
    "Sandi": {
      "version": "1",
      "argv": ["ruby", "scripts/sandi_tool.rb"],
      "inputs": [],
      "outputs": ["pass", "counts", "regressed", "excerpt"],
      "capabilities": {"network": false, "writes": true},
      "limits": {"timeout_seconds": 1800, "max_output_bytes": 200000}
    }
  }
}
```

Outputs: `pass`, `counts` (per file, offenses now against `.sandi-baseline.json`),
`regressed` (files that rose or are new) and `excerpt`. When `pass` is not `true`
the node fails, records bounded `evidence` on the attempt, and routes the run
back to `BUILD` through the coordinator's `VERIFY -> BUILD` repair path so `BUILD`
produces a fresh candidate commit and `build_manifest`. `Progress.assert_ready!`
keeps the stage from starting while the gate is failed, and the changed candidate
gets a fresh attempt that runs Sandi again. Counts explain a failure but never
decide it.

## Configure a local Giraffe run

For work on this repository, [giraffe-local.json](giraffe-local.json) is a
complete macOS example. Copy it to `.giraffe/local.json` **in a clean Giraffe
checkout** after installing dependencies. Review the base and target before
launch. The profile uses Claude, requires a working login, runs `bin/test`
and Sandi, and caps every derived workflow at Verify. The RuboCop cache lives
under the ignored `.giraffe` directory so it works in the check sandbox. Install
Node for the panel tests and put Orca's CLI on the path for worker tests.
Giraffe runs each changed test file again during verification, including
JavaScript tests that use Node's built-in test runner.

```sh
mkdir -p .giraffe
cp docs/giraffe-local.json .giraffe/local.json
echo '{"action":"workflows"}' | bin/giraffe control --config .giraffe/local.json
```

For another repository, start with its [normal configuration](running.md#configuration).
The following example adds two model choices, a named check and a required gate
before publication. Merge these fields into the configuration file. Omit
`workflow` to keep the regular default.

```json
{
  "workflow_models": ["haiku", "opus"],
  "workflow_checks": { "Lint": ["bundle", "exec", "rubocop"] },
  "workflow": {
    "name": "Team release",
    "finish": "PUBLISH",
    "settings": { "PLAN": { "budget": 1.5, "prompt": "Include accessibility checks." } },
    "nodes": [
      {
        "id": "w-signoff", "name": "Release sign-off", "kind": "approval",
        "before": "PUBLISH", "after": [],
        "prompt": "Do you approve pushing this verified commit and opening the draft?"
      }
    ]
  }
}
```

## Move a template between configurations

Use the [local control API](graph-api.md#local-commands) to read an entry's
editable `template`. For example, export a workflow whose ID is `local-development`.
The following example uses `jq` and two trusted configuration files.

```sh
echo '{"action":"workflows"}' | bin/giraffe control --config source.json |
  jq -e '.entries[] | select(.template.id == "local-development") | .template' > template.json
```

Review the file before sharing it. It contains custom instructions. Install any
parents first and configure the destination's trusted checks and models. Use
a new ID and version zero for a copy. Validate the copy against the destination
before saving it with that library's revision.

```sh
jq '.id = "my-local-copy" | .version = 0' template.json > copy.json
jq '{action:"validate_workflow", template:.}' copy.json | bin/giraffe control --config target.json
echo '{"action":"workflows"}' | bin/giraffe control --config target.json > library.json
jq --slurpfile library library.json '{action:"save_workflow", revision:$library[0].revision, template:.}' copy.json |
  bin/giraffe control --config target.json
bin/giraffe start ENG-123 --config target.json --workflow my-local-copy --dry-run
```

Every run pins the effective graph, ancestors, configuration and approved base.
A changed definition after review requires a fresh review. Editing a saved
template affects future launches. In-flight graph changes are separate work.

## Project and milestone runs

A Linear project runs as a hierarchy: a project run starts milestone runs, and
each milestone run starts issue runs. Every level is its own Giraffe run with
its own run ID. The parent records each child's run ID, launch request ID and
outcomes before it starts the child, so a restart, reconnect or expanded graph
never starts a second child. Orca only displays the hierarchy. Opening a level
reads it and never launches or reopens work.

**Preview.** Before launch, the preview lists milestones, issues and blockers.
Milestone membership and blockers are separate: a milestone alone never blocks
an issue. Only explicit `blocks` and `blockedBy` relations count. A blocker
outside the project or an unresolved reference is a missing link, and a
circular chain is a cycle. Either one makes the project unschedulable and
nothing starts.

**Per-edge outcomes.** Each blocker edge names the outcome the blocking issue
must reach: `verified`, `draft_pr`, `delivered`, `merged` or `approved`. The
default is `merged`. A published draft PR (`draft_pr`) never satisfies
`delivered` or `merged`. Only work that depends on an unfinished, parked or
failed item waits, and the view names what it waits on.

**Keeping it moving.** `project_start` and `project_tick` each start what is
ready once. `project_run` keeps doing that until the project ends:

```sh
bin/giraffe project_start PROJECT_ID --config giraffe.json --workflow giraffe-project-stack
bin/giraffe project_run /absolute/path/to/run.jsonl
```

It checks every 30 seconds (`--interval SECONDS` changes that) and prints a line
when an issue's state changes. It returns `delivered` when every issue is
delivered or merged, `cancelled` when the project is cancelled, and `stopped` when no issue
run is working and nothing else can start. A `stopped` result lists each issue
with its run path, pull request, open questions and the reason it stopped, plus
`waiting_on` for the issues that have not started. Answer the question, resume
that issue run or merge the pull request, then run `project_run` again.

Issue runs are separate background processes. Stopping `project_run` stops none
of them, and a second start never launches an issue twice. The host must stay
running. An issue run whose process died is reported, not restarted.

**Caps.** `max_active_milestones` (default 2) limits running milestone runs.
`max_active_issues` (default 2) limits running issue runs across the project.
`per_milestone_cap` (default none) limits running issues in one milestone and
never exceeds the global cap.

**Pinned snapshot.** At launch the reviewed project graph is pinned on the
project run with a SHA-256 fingerprint, as `Control::Review` does for a single
run. It is written once, and a second pin is refused. If Linear changes later
(new blockers, removed issues, moved milestones), the run keeps using the
pinned graph. The project snapshot reports the change as `drift`, and the panel
shows it as information. Drift is read-only: it never alters the running
project, the scheduler or any child. To use the changed graph, review and
launch a new project run.
