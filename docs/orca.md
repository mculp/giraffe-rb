# Giraffe in Orca

Open **Giraffe → New run**, paste a Linear identifier or issue link, select a
workflow and choose **Review run**. Expand the workflow to check its steps.
Check the target, commit, budget and where the run stops.
**Start run** launches a separate Giraffe process and opens its workflow.
Only the harness can choose the next step, execute checks or publish a draft PR.

## Verify the result

**Verified** means the workflow stopped locally. **Draft PR** shows the
repository and PR number recorded at Publish for the displayed commit.
Select that reference to open GitHub and check the current head and draft
state. Orca may ask for confirmation before opening the browser. If the host
cannot open the link, the panel shows a selectable address. For a different
or unknown GitHub host, the panel shows the recorded name and number without
constructing a GitHub.com link.

The run list shows **Draft reported** until you open a run to check its
publication record. **Unconfirmed** means the record does not establish a
draft for this commit. Check the journal and GitHub before retrying.
**Simulated** appears on a sample Publish in Preview. Samples never create
a branch or a pull request.

If a mirror falls behind, a sync, cancellation or saved decision can keep
uploading after the panel stops waiting. Refresh to check the recorded state
before retrying. Confirm the cancellation has synced before restoring elsewhere.
If the writer stopped after recording Publish, Resume can finish
the status update without pushing again.

![The sample review shows the target, commit, budget and runner before launch](orca-launch.png)

## Read an artifact

Open a step in **Workflow** or find it in **Artifacts**. Expand the record
and select **View artifact**. Check the attempt, commit and status before
using a result. You can read invalidated and superseded evidence from
earlier attempts. **Back** or **Esc** returns to the selected record.

**Read** groups the artifact fields and shows unmet acceptance criteria first.
**JSON** shows the same filtered fields in their recorded order. A Giraffe
ID identifies one entry in the run’s artifact journal. A Temper mirror has
its own IDs. This reader always uses the local journal, including for a
restored run. It never fetches a remote copy.

Only an explicit request loads content into the panel. Giraffe checks the
recorded reference, byte length and SHA-256 against the local file. The
reader accepts supported JSON up to 1 MB and limits the preview to 60 KiB.
It omits fields such as raw command output, ticket descriptions, saved
answers and screenshot bytes. It withholds records that match known
credential patterns. Free text can still contain private details. Review
the preview before sharing it.

The same read is available from a terminal with the two IDs and a trusted
runs directory.

```sh
bin/giraffe artifact RUN_ID ARTIFACT_ID --runs-dir /path/to/.giraffe/runs
```

A tool step that stored outputs lists a `tool_result` artifact, addressed by
its attempt ID. A selector step also carries `selector` in the run snapshot,
with `tests`, `fallback` and `reason`. Both show only known fields, with
credentials and host paths scrubbed, and long lists are shortened.

## Try it offline

From this checkout, build a standalone copy of the panel with Node.js and open
the resulting file in a browser.

```sh
mkdir -p .giraffe
node scripts/orca_preview.mjs > .giraffe/Giraffe-preview.html
```

In **Preview**, try **New run → Workflow Studio**. Open the workflow list, pick
**Storefront release** and inspect the human approval before Publish.
Choose **Use for new run → Review run → Open sample run** with `DEMO-42`.
Open **Activity** to see the sample run stop at the approval. A custom preview
uses fictional timestamps and stops at the first question or approval.
Changes made to preview workflows last only until the panel reloads.
You can also inspect `DEMO-41` and `DEMO-39` from the list icon. Samples never
call Linear, start a process or spend budget. Use **View local runs** from the
list to leave Preview in Orca.

## Install in Orca desktop

Add `plugins/giraffe` under **Settings → Plugins → Development folders**.
The gem includes the same folder under its install directory, which you can
find with `bundle info giraffe-rb --path`. Alternatively, run these commands
from the checkout or gem directory.

```sh
orca plugin inspect ./plugins/giraffe --json
orca plugin dev load ./plugins/giraffe --json
orca plugin open local.giraffe --panel runs
```

Review the access before approving. The plugin requests only the `settings:own`
Orca capability. Its trusted Node worker runs with your machine access and
can invoke local tools. Orca watches a development folder and reloads edits.
Use trusted code, executables, repositories, configurations and run directories.
If Orca reports `approval_required`, review the grant and follow its instructions.
The plugin targets Orca desktop 1.4.246 or newer and was tested on 1.4.308.

## Configure a target

Save a [Giraffe configuration](running.md#configuration) for the repository you
want to change. Set absolute paths under **Settings → Plugins → Giraffe**.

| Setting | Purpose |
| --- | --- |
| Giraffe executable | This checkout's `bin/giraffe` or an installed executable with the `control` command |
| Giraffe configuration | A trusted `giraffe.json` file. This selects one repository and its `runs_dir` and enables controls. |
| Ruby executable | Optional absolute path to Ruby 3.4+ with `json_schemer` available. Useful when Orca has a different PATH. |
| Read-only runs directory | With the configuration field empty, use the executable and this directory to inspect journals only. |

For a source checkout, the following commands print the executable paths and
check the configuration without creating a run. Substitute your configuration path.

```sh
ruby -e 'puts File.expand_path("bin/giraffe")'
ruby -rrbconfig -e 'puts RbConfig.ruby'
echo '{"action":"observe"}' | bin/giraffe control --config /absolute/path/to/giraffe.json
```

The worker launches Giraffe from your home directory with a limited environment.
Make sure that Ruby can load its dependencies there. Relative configuration
paths resolve from the configuration file. The worker uses Orca's local Linear
connection, so check that `orca linear issue ENG-123 --environment local --json`
can read your issue. The panel has no API key field. Direct CLI starts can
still use [the CLI's Linear credentials](running.md#commands).

A live Claude run also needs a working Claude Code login, Git access to the
target and GitHub CLI authentication for publication. Configure project checks
and a spec command that work in a fresh worktree. See [the runner and sandbox
requirements](running.md#configuration).

## Customize the workflow

Use **Workflow Studio** to build and save a template. Select the settings
icon to name a copy, choose its parent and set **Stop after**. For local
development choose **Local verification**. Choose **Plan only** for a plan
without implementation. **Deliver through CI and review** is the default.
**Draft PR** is a built-in option that ends after opening the draft.
The plus beside a step inserts a node immediately before it. Select an existing
step to inspect its dependencies or change its model, instructions and budget
where supported.

![Workflow Studio with a Sandi check and human approval before Publish](orca-studio.png)

**Save workflow** validates the graph in Giraffe. **Use for new run** returns
to the issue you were entering. **Use by default for this repository** remembers
your choice in this panel, using local browser storage when available. Clear
the checkbox to return to the repository default. See [Workflow Studio](workflows.md)
for inheritance, portable templates, trusted checks and the local Giraffe preset.

## Start a run

1. With an empty configured directory the panel opens **New run** automatically.
   Otherwise choose **New run** in the header. Enter `ENG-123` or paste a
   `https://linear.app/…/issue/ENG-123/…` link. **The configured repository
   stays selected regardless of the issue prefix.**
2. Select the workflow. **Review run** reads the ticket, resolves the local Git ref and checks the
   checkout. For Claude, the GitHub push destination must match `github_repo`.
   Review creates no run. Fetch the target repository first if your local
   `origin/main` is out of date. Hover over the short commit to see the full SHA.
3. **Start run** reads the issue and target again. Changes to the ticket, workflow,
   configuration or commit require a fresh review. A dry-run configuration prevents
   launch. Any real model call can spend budget. **Draft PR** and **Deliver
   through CI and review** can publish. Giraffe reads the ticket without editing it.
4. The panel opens the accepted run by ID. It keeps running if you close the
   sidebar. The execution host must stay on. If confirmation is lost, choose
   **Retry request** to reuse the same request ID or **Check local runs** to
   inspect what happened. A fresh review creates a new request and can start
   another run for the same issue.

## Follow the workflow

![Sample workflow waiting for a human check](orca-preview.png)

![Run stopped at the fix-round limit, with its red stopped state and guide](orca-stopped.png)

![Artifacts tab on a paused run](orca-artifacts.png)

- **Answer** saves one response. Leave out credentials. Answer every open
  question, then select **Resume** and confirm to continue. Saving an answer
  alone cannot spend model budget. The form holds your draft while open.
- **Review approval** shows the exact verified commit, the diff summary and
  verification digest/evidence the controller recorded (missing items are said to be
  missing). **Approve step** records your decision for that candidate and gate.
  **Request changes** records `ChangesRequested` with an optional note and keeps
  publication blocked. **Resume** is a separate action. Editing a template only
  affects future runs.
- **Add a step before Publish** (the dashed connection above Publish, shown
  while Publish has not started) lists every node type with what it requires,
  what it can do and, when unavailable, why. Choose Human Approval, or type
  “Add a Human Approval gate before Publish”. Both routes show the same path
  through `Human Approval → Publish`, labelled **Proposed (not
  enforced)**. Only after you confirm and the engine records the revision does
  the panel show **Accepted (enforced)**. If Publish already started, the panel
  says it is **too late**, no gate was added and the run is not protected.
- **Cancel run** asks for confirmation and stops an active writer at its next
  safe point. Cancellation keeps the journal and worktree. A cancelled run
  cannot resume. Publication cannot be undone from the panel.
- **Sync** appears for idle mirrored runs. It retries the configured mirror
  without advancing the workflow. Local-only runs have no mirror to sync.
  A failed sync displays a redacted banner and footer status for
  `missing_context`, `access_denied` or `incomplete_sync`, never a complete run.
  Retrying keeps progress, adds no duplicates and is refused if the writer's
  destination differs from the one frozen at run start.
- **Storage** in Review, New Run and the run footer shows the effective store,
  backend and destination from `giraffe.json`, read-only (`Backend: Local` /
  `This machine` for local runs, never `Temper`). Local runs need no Temper
  login and make no Temper requests. Credentials and private host paths are
  never shown or stored. See [storage](running.md#choosing-local-or-temper-storage).
- **Restored runs** from Temper open read-only without the original machine's
  repository or worktree, show an inspection banner, and expose no mutating
  buttons (`Resume`, `Cancel`, `Sync`). **Artifacts** re-checks each
  artifact's SHA-256 digest and byte size per artifact without wiping out the
  tab, flagging tampered (`Mismatch`), missing (`Missing`), or uncopied binary
  (`Not stored here`) artifacts and never showing them as valid.
- Giraffe computes the available actions and checks the run revision on every
  change. If a form is stale, copy any text you need, refresh and review the
  latest state. Runs with incompatible settings remain available for inspection.
- **Workflow** shows dependencies, attempts and blockers on one graph.
  The default run advances from Publish through CI Watch, Bot Feedback,
  Validate, Review App, Desc Sync and Done. **Draft PR** and earlier endings
  show remaining steps under **Out of this run's scope**, with reasons.
  Failed and skipped steps have their own sections. Build review appears
  with Build evidence. A PR head mismatch pauses the run before outside effects.
- **Paused and stopped runs**: a paused run shows a guide below the header that
  says what happened and why, lists failing checks, output excerpts and the
  latest review artifact, and links to **Artifacts** and **Activity**. It
  explains how to fix the code or configuration and **Resume**, or cancel and
  start a fresh run when the frozen configuration must change. Resuming keeps
  the journal, worktree and artifacts. An ordinary pause stays gold. A run
  stopped at the BUILD fix-round limit shows a red **Stopped** badge and a red
  stopped BUILD step, each with an alert icon, never color alone.
- **Artifacts** shows hashes, origins and the candidate each record covers.
  Earlier results are marked stale. Select [View artifact](#read-an-artifact)
  to read a filtered preview. Live refresh pauses during the read and resumes
  when you go back.
- **Activity** shows the latest 100 numbered coordinator events alongside
  attempts on added steps. Edges back to Build show their reason and finding ID.
  Check, review and decision rows have timestamps
  and attempt numbers when available. Older attempts without a time appear
  last. Superseded decisions remain visible as history.
- The budget includes outstanding reservations. Local reads normally refresh
  every 4.5 seconds while inspecting runs. A failed read keeps the last
  snapshot visible.

## Troubleshooting and tests

If the panel shows **Preview**, set the executable and configuration, then use
the list icon and **View local runs**. The read-only directory setting does
not enable actions. If a writer stops unexpectedly, inspect the worktree and
[run status](running.md#background-execution) before resuming. There is no
automatic restart after a crash or reboot.

A run must live directly under the configured root and contain `run.jsonl` and
`run.state.jsonl`. Restored runs may have other directory names. Keep a single
copy of each run ID under the root. For oversized runs use `giraffe graph` or
`giraffe events`. See [the local interface](graph-api.md#local-commands).

```sh
tests/controller_test.sh
tests/observer_test.sh
tests/control_test.sh
tests/workflows_test.sh
tests/workflow_activity_test.sh
tests/orca_test.sh
tests/orca_panel_test.sh
bundle exec sandi
```

The worker test mounts the plugin with a test host, a simulated Linear lookup
and a real detached Giraffe writer in a disposable project. It skips without
the Orca CLI. The panel test uses a test bridge in headless Chrome. Run it in
a normal checkout. It skips if Chrome is absent or the sandbox denies Chrome's
local profile socket. Neither installs the plugin. To remove a development
copy, run `orca plugin dev unload ./plugins/giraffe`.
