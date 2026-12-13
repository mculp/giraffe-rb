# Giraffe in Orca

Open **Giraffe → New run**, paste a Linear identifier or issue link, and choose
**Review run**. Check the issue, target repository, commit, draft PR base and
budget. **Start run** launches a separate Giraffe process and opens its workflow.
Only the harness can choose the next step, execute checks or publish a draft PR.

![The sample review shows the target, commit, budget and runner before launch](orca-launch.png)

## Try it offline

From this checkout, build a standalone copy of the panel with Node.js and open
the resulting file in a browser.

```sh
mkdir -p .giraffe
node scripts/orca_preview.mjs > .giraffe/Giraffe-preview.html
```

In **Preview**, try **New run → Review run → Open sample run** with `DEMO-42`.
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

## Start a run

1. With an empty configured directory the panel opens **New run** automatically.
   Otherwise choose **New run** in the header. Enter `ENG-123` or paste a
   `https://linear.app/…/issue/ENG-123/…` link. **The configured repository
   stays selected regardless of the issue prefix.**
2. **Review run** reads the ticket, resolves the local Git ref and checks the
   checkout. For Claude, the GitHub push destination must match `github_repo`.
   Review creates no run. Fetch the target repository first if your local
   `origin/main` is out of date. Hover over the short commit to see the full SHA.
3. **Start run** reads the issue and target again. A changed ticket, configuration
   or commit requires a fresh review. A dry-run configuration prevents launch.
   A confirmed run uses the reviewed commit and can spend model budget, push a
   branch and open a draft PR. Giraffe reads the ticket without editing it.
4. The panel opens the accepted run by ID. It keeps running if you close the
   sidebar. The execution host must stay on. If confirmation is lost, choose
   **Retry request** to reuse the same request ID or **Check local runs** to
   inspect what happened. A fresh review creates a new request and can start
   another run for the same issue.

## Follow the workflow

![Sample workflow waiting for a human check](orca-preview.png)

- **Answer** saves one response. Leave out credentials. Answer every open
  question, then select **Resume** and confirm to continue. Saving an answer
  alone cannot spend model budget. The form holds your draft while open.
- **Cancel run** asks for confirmation and stops an active writer at its next
  safe point. Cancellation keeps the journal and worktree. A cancelled run
  cannot resume. Publication cannot be undone from the panel.
- **Sync** appears for idle mirrored runs. It retries the configured mirror
  without advancing the workflow. Local-only runs have no mirror to sync.
- Giraffe computes the available actions and checks the run revision on every
  change. If a form is stale, copy any text you need, refresh and review the
  latest state. Runs with incompatible settings remain available for inspection.
- **Workflow** shows dependencies, attempts and blockers. **Outside the harness**
  lists later gates. A draft PR still has follow-up gates. **Evidence** shows
  hashes, origins and which candidate each record covers. The panel omits
  artifact bodies, saved answers, prompt inputs and screenshots.
- **Activity** keeps the latest 100 execution events. The budget includes
  outstanding reservations. Local reads normally refresh every 4.5 seconds
  while inspecting runs. A failed read keeps the last snapshot visible.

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
