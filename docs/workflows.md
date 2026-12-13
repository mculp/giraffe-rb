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
| Plan only | Triage, Worktree, Investigate, Reproduce and Plan. No Build or publication. | `planned` |
| Local verification | The above, then Build and Verify. The candidate stays in its worktree. | `verified` |
| Draft PR | The verified candidate is pushed and a draft PR is opened. | `draft_pr` |

A failed verification follows the existing repair path back to Build. Local
verification ends **only after a successful Verify**. CI Watch, Review App and
other post-publication stages are outside these workflows. A draft can still
need those checks. The original default graph shows them separately.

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

Use **Wait for** to connect added nodes at the same insertion point. Nodes
without a connection share the core step's prerequisites. Every branch must
finish before the core step can start. The current harness executes eligible
nodes one at a time, in a stable order. Cycles, missing links, unknown commands
and illegal placements are rejected. Move a dependent node or clear its link
before moving its prerequisite. Removing a node clears its local links.

A custom check is additional to the normal Build and Verify checks. Keep those
mandatory checks in `checks`. The panel can choose a configured label and
cannot supply executables, shell text, credentials or a working directory.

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

Changes stay in the editor until **Save workflow**. Undo and redo operate on
the draft. A successful save increments its version and revalidates descendants.
Concurrent edits return a conflict. Reload and keep the draft as a copy to
avoid overwriting another editor's work. Each repository can store 32 templates.
Each effective definition permits 24 additional nodes, up to 48 KiB total.
The panel also limits the size of the expanded library.

Adding a check or model to the trusted catalog leaves the controls for
earlier runs available. Removing a previously configured option or changing
its command disables those controls. An existing run keeps its pinned copy.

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
template affects future launches. In-flight graph changes and nested
project or milestone runs are separate work.
