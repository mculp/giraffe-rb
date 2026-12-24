# Running the Ruby harness

This is the first executable slice of the design: ticket → triage → isolated worktree → reproduction
→ plan, which researches the repository → build with independent review → verification → draft PR.
The existing coordinator remains the authority for dependencies, mutation leases, evidence, candidate
invalidation, and red edges. Model calls cannot select transitions, execute project commands, commit,
or publish.

The default workflow continues automatically on the same graph after opening the draft.
It runs CI-WATCH, BOT-FEEDBACK, VALIDATE, REVIEW-APP (with the plan's browser scenarios), DESC-SYNC and DONE, and returns
`delivered` only when DONE completes. Each step is shown as running, pending, out of scope or skipped
(with a reason). Results are bound to the PR head; red CI returns to BUILD; reruns and replays
cannot repeat a deployment, reply or PR edit. A workflow can add a
[risk assessment and implementation notes](workflows.md) before DONE; the default workflow has neither yet. A Linear project runs
with `project_start` and [`project_run`](workflows.md#project-and-milestone-runs). Cloud launching and the other
knowledge writes remain follow-up work. SELF-REVIEW stays retired; review happens inside BUILD.
Choose an earlier [workflow ending](workflows.md) for `draft_pr`, `verified` or `planned`.
Linear integration reads tickets; posting plans or changing ticket state is not implemented yet.
A workflow can [turn on INVESTIGATE](workflows.md#research-before-the-plan), which reads the supplied
ticket and local repository from three fresh perspectives before the plan. Fetching linked private
documents and remote prior art is not implemented yet.

## Configuration

Needs Ruby 3.4+, Git, Claude Code 2.1.312+ for model calls, `gh` for draft publication, and a Temper CLI login for mirrored mode with
the Temper backend. Installing the `giraffe-rb` gem through Bundler installs `json_schemer` too.
The SQLite backend also needs `gem install sqlite3`.
No TypeScript runtime is needed. Configure Git author identity and fetch the target repository's
base ref before starting. Paths below resolve relative to the configuration file.

```json
{
  "repo": "../your-app",
  "github_repo": "your-org/your-app",
  "base": "origin/main",
  "pr_base": "main",
  "runs_dir": "./.giraffe/runs",
  "store": "mirrored",
  "backend": "temper",
  "context": "+your-team/giraffe-runs",
  "checks": [["bundle", "exec", "rspec"]],
  "lint": [["bundle", "exec", "rubocop"]],
  "screen_checks": [],
  "spec_command": ["bundle", "exec", "rspec", "{spec}:{line}"],
  "runner": "claude",
  "model": "sonnet",
  "models": {"plan": "opus", "review": "opus", "audit": "opus"},
  "call_budget_usd": 3.0,
  "run_budget_usd": 25.0,
  "instructions": ["../your-app/CLAUDE.md"],
  "skills": {
    "build": ["../your-skill/SKILL.md"],
    "review": ["../your-review-skill/SKILL.md"]
  }
}
```

A `mirrored` store copies the run's records to a `backend` as they are written. `temper` is the default, so
`backend` can be left out, and a run started before the key existed mirrors to Temper as it always has.
With Temper, `context`, the Temper context ref, is required when `store` is `mirrored`.

`"backend": "sqlite"` mirrors to a SQLite file instead, with no Temper needed:

```json
"store": "mirrored",
"backend": "sqlite",
"database": "./.giraffe/giraffe.sqlite3"
```

`database` is a file path resolved against the configuration file, like `repo` and `runs_dir`. It defaults
to `giraffe.sqlite3` inside `runs_dir`. One file holds many runs, as one Temper context does. `context` is
only for Temper and `database` only for SQLite; a key the chosen backend does not read is refused. Any
other `backend` is refused. The `sqlite3` gem is loaded only when SQLite is chosen; without it the run
stops with a message naming `gem install sqlite3`.

### Finding the configuration

Without `--config`, `start`, `project_start`, `control`, `doctor` and commands given a run ID look in the current
directory, then in each parent up to the root of the Git checkout. The first of `.giraffe/config.yml`,
`.giraffe/config.yaml`, `.giraffe/config.json`, `giraffe.json` and `config/orca.json` wins. Nothing outside a
checkout is used, and a file another user owns is refused. A configuration names commands to run and can turn off their
sandbox, so run Giraffe only in a checkout you trust, or pass a `--config` you have reviewed. `control --dir DIR` starts looking in `DIR`.
`runs` does not look: without `--config` or `--runs-dir` it lists `.giraffe/runs` in the current directory.

### Sharing configuration with `extends`

A configuration can build on others, given as one entry or a list:

```yaml
extends:
  - ../shared/giraffe          # a directory holding config.yml, config.yaml, config.json or giraffe.json
  - your-org/giraffe-pack@v1   # an installed pack
checks:
  - ["bin/test"]
```

An entry is a file, a directory, or `OWNER/REPO@REF`. Packs are read from the directories in `GIRAFFE_PACK_PATH`,
or from `~/.cache/giraffe/packs`, as `OWNER/REPO/REF` or `OWNER/REPO@REF`; Giraffe never downloads one. A pack can
name commands and tools to run, so extend only packs you trust.

Entries apply in order, and the configuration itself applies last:

- `instructions`, `ignored_checks`, `shell_writes`, `shell_domains`, `screen_check_paths`, `workflow_models` and each
  role in `skills` accumulate.
- `models`, `check_env`, `workflow_checks` and `workflow_tools` merge by key.
- Any other key replaces the inherited value.

A pack's `instructions` and `skills` paths resolve inside that pack, even when the file is missing. A `workflow_tools`
argument is resolved the same way only when it names a file the pack contains. The sandbox
hides the home directory from a tool that declares `network: true`, so keep a pack with such a tool outside it and
point `GIRAFFE_PACK_PATH` there. `repo`, `runs_dir` and other paths
resolve against the configuration being loaded. Cycles, unknown keys and chains deeper than 8 are refused.

### Choosing local or Temper storage

`giraffe.json` is the only place storage is chosen; Orca reads and displays it but does not edit it.

- **Local only:** `"store": "local"`. No Temper login is needed and a run makes no Temper requests.
  Review shows `Backend: Local` and `Destination: This machine`, never `Temper`.
- **Temper:** `"store": "mirrored"` with `"backend": "temper"` (the default) and `"context"` set to the
  destination context ref, for example `+your-team/giraffe-runs`.
- **SQLite:** `"store": "mirrored"` with `"backend": "sqlite"`, as above. Existing configurations,
  including SQLite ones, keep working unchanged.

Orca shows the effective store, backend and destination (This machine, Temper context, or SQLite file name)
read-only in Review, New Run, and the run footer. It never shows credentials or private host paths. The
destination is frozen at revision 1 when a run starts; later edits to `giraffe.json` affect only new runs.

### What goes to Temper and what stays local

In Temper mode these are stored together in the run's context: artifact contents and references, the run
context needed to understand decisions, and metadata: workflow version, attempts, transitions,
approvals, candidate commits and status. Each artifact keeps its links to its attempt and run.

These stay on the machine that ran the work and are never mirrored:

- the worktree, sandbox state and caches
- host-specific absolute paths (`worktree_manifest` records only `branch` and `base_sha`; coordinator
  manifests and mirrored `giraffe-harness-state` records have host paths scrubbed by `MirrorScrub`)
- binary screenshots (only their digests are mirrored)
- `.requests` idempotency receipts
- host lock files
- raw local subprocess logs

Credentials are never stored, in run records, journals, `.sync.json` or the Orca panel; failure text is
redacted before it is recorded.

Moving a run that already started as local into Temper is not promised. Choose the store before launch.

Commands are argument arrays. At least one executable check is mandatory, and so is `spec_command`, which
selects the spec or example named by an audit. It must name `{spec}`; `{spec}` and `{line}` are
substitutions in those arguments, never shell interpolation. For a whole-file run, `{spec}:{line}` becomes
just the path, an argument carrying `{line}` without `{spec}` is dropped, and one carrying both keeps the
spec with an empty line. A flag and its value as two arguments, `--line {line}`, is refused: a whole-file
run could only drop half of it, so write `--line={line}`. For frameworks without line filtering, configure
the command to run the named spec file. Each proof runs in its own new checkout, so `spec_command` must
work without anything a check generated or installed in the worktree: a post-checkout hook's files are
there, but when specs need dependencies otherwise, make the command install them.

That hook runs on every checkout, on the checked-out commit's files and outside the check sandbox, so keep
it to what you would run on unreviewed code. It gets 600 seconds and the same reduced environment as a
check, so it reads any credentials it needs from its own files. If it fails, the run pauses with the hook's
error and resuming tries again; a worktree the run never finished making is removed and made again, so BUILD
cannot be paid to work in one that lacks what the hook provides. BUILD may not edit `.husky` or a
`core.hooksPath` inside the tree, though a hook calling other project files will run BUILD's versions of
them. Harness commits and pushes run no hooks.

A changed file counts as a spec, and owes a mutation audit, by each language's naming convention: `*_spec.rb`;
`*_test.rb` and `test_*.rb` under `test/` or `tests/`; `*.test.*`, `*.spec.*`, `*_test.*`, `*.cy.*` and anything
in `__tests__/` for JavaScript and TypeScript; `*_test.go`, `*_test.py`, `test_*.py`, `*_test.exs`; `FooTest` or
`FooTests` for Java, Kotlin, PHP and Swift; and top-level files in Rust's `tests/`. A spec named anything else
is not audited. There is one `spec_command`, so a repository with specs in two languages needs one that
dispatches on the file. The harness checks coverage of changed spec **files** and validates cited lines; exhaustive discovery of every
example is not yet enforced. The model is asked to audit every example the diff adds or changes. A check that passes its time or
output limit counts as failed, with exit 124. Anything in a check's output that looks like a secret reaches
state and prompts as `[REDACTED]`.

On macOS, checks default to a filesystem/network sandbox with controller credentials removed from
the environment. It permits writes in the worktree and temporary directories, so lint and builds can
work. That includes macOS's per-user temporary directory (`_CS_DARWIN_USER_TEMP_DIR`), because BSD
`mktemp` writes there regardless of `TMPDIR`. This is not a multi-tenant isolation boundary. On Linux, use a disposable isolated execution
host and explicitly configure `"sandbox_checks": false`; a Linux sandbox backend is not implemented.
Repositories needing databases or external services need an execution environment that provides them.
The current macOS profile denies network access, including network-based database connections.
To run an individual trusted check outside Seatbelt, list its exact argument array in
`unsandboxed_checks` as well as in `checks` or `lint`. For example, `"unsandboxed_checks": [["bin/test"]]`
lets that suite launch its own sandboxes and browser. The check still uses the filtered
project environment and the worktree guard.

Instruction and skill files are explicitly selected, snapshotted with hashes, and supplied only to the
named roles. Arbitrary user/project settings, hooks, commands, MCP servers, and session history are
not loaded. The Claude process receives Read/Grep/Glob and, for BUILD only, scoped Edit/Write and a
sandboxed shell. The harness still runs every check itself. CLI permissions are defense in depth, not
isolation from hostile source code.

### BUILD's shell

BUILD's writer has an unrestricted Bash tool, so it can run `bundle install`, `bundle lock`, `npm install`, migrations,
read installed packages, and run targeted specs and linters in its own turn instead of asking a person or hand-editing
lockfiles. Three things contain it:

- **Claude Code's sandbox** (`build_sandbox`, default `"standard"`), passed with `--settings`. Commands write in the
  run's worktree, temporary directories, `shell_writes` (default `~/.bundle` and `~/.gem`), and the running Ruby's gem
  directory. In `"standard"` mode, Giraffe also automatically detects target-repo Ruby and Node package caches and
  version managers (`GEM_HOME`, `GEM_PATH`, `BUNDLE_PATH`, `.bundle/config`, `mise`, `rbenv`, `asdf`, `chruby`, `rvm`,
  Homebrew Ruby gems, and `npm`/`pnpm`/`yarn`/`corepack`/`nvm`/`nodenv`/`volta`/`fnm`), while keeping `$HOME` and all
  credential stores in `lib/giraffe/sandbox/seatbelt.rb` unreadable. In `"strict"` mode, auto-detection is skipped and
  writes are restricted to the worktree, temporary directories, `shell_writes`, and Giraffe's `Gem.dir`. Shell startup
  files in home remain unreadable, so tokens they export do not reach a command. The network reaches only
  `shell_domains` (default RubyGems, GitHub, and npm; supports exact hosts, `*.subdomain` wildcards, or `"*"` when you
  explicitly opt in for corporate proxies or multiple private registries). Setting `"build_sandbox": "off"` runs BUILD's
  Bash unsandboxed while still scrubbing credentials, disabling Git credential helpers, and checking Git state after
  every writer turn.
- **A scrubbed environment.** The call inherits only safe project, toolchain, and proxy variables (never controller,
  GitHub, Linear, or Temper tokens), plus the model login, which Claude Code strips from the commands it runs. Git gets
  no credential helper and never prompts in all `build_sandbox` modes (`"standard"`, `"strict"`, and `"off"`), because
  macOS's keychain can otherwise supply a GitHub login.
- **A git-state check after every writer call.** The branch, HEAD, origin, every ref this run could make or move,
  git's configuration and its hooks must be as they were before the call — including when `"build_sandbox": "off"`. Only
  the engine commits. Any difference refuses the batch and stops the run, naming what changed. Refs belonging to another
  run's worktree are left out, so runs on one repository do not trip each other.

```json
"build_sandbox": "standard",
"shell_roles": ["build"],
"shell_writes": ["~/.bundle", "~/.gem"],
"shell_domains": ["rubygems.org", "*.rubygems.org", "github.com", "*.github.com", "*.githubusercontent.com", "registry.npmjs.org", "*.npmjs.org"]
```

`shell_roles` names the writer roles that get the shell; any other step keeps read and edit tools only. Add extra
writable cache directories to `shell_writes` and private package registries or proxies to `shell_domains` (for example
`"gems.example.com"`, `"*.example.com"`, or `"*"`), or set `"build_sandbox": "off"` when an isolated host needs
unsandboxed commands. VERIFY is unchanged: it re-runs the specs, the mutation checks and the acceptance audit on its own.

### Screen checks

Nothing else in a run can see layout, so a repository with a screen declares what can:

```json
"screen_checks": [
  ["/bin/sh", "-c", "npm_config_cache=\"$TMPDIR/npm\" npm i --no-audit --no-fund && npm run horde -- --shots {shots}"]
]
```

VERIFY runs them after the ordinary checks pass, on every ticket, each in a new checkout of the candidate with
`{shots}` replaced by a directory for its screenshots. They run in the same sandbox as any check, with one difference:
the network is open, because a browser suite needs it. So this is the candidate's code with the network: it can reach
anything on localhost and send what it can read to anywhere. That is why it reads nothing in the home directory but the
tools on its PATH, the `lib` and `libexec` beside them and git's configuration, and never the credential stores listed
in `lib/giraffe/sandbox/seatbelt.rb`. A suite that needs more of home fails, such as one using Playwright's own browsers rather
than the system Chrome, or a version manager's shims rather than its tool's own directory on PATH. No check can reach
the keychain, and Chrome depends on that here: with that rule removed, Chrome in the fixture's check cannot draw. Writes
stay in the checkout and temporary directories, which is why the command above moves npm's cache. Chrome cannot start
its own sandbox inside this one, so it needs `--no-sandbox`, which Playwright passes by default. An ordinary check can
still read the rest of home and leave it in a temporary directory for a screen check to send, so this narrows what can
leave by accident, and is no boundary against hostile code.

A screen check that exits nonzero sends VERIFY red, and BUILD gets its output in the fix batch. Otherwise every `.png`
left under `{shots}` is kept in the run's `screenshots/<attempt>/`, with its digest in the verification artifact, and
the auditor must open each one and rule it `fits` or `broken` by name. A picture ruled `broken` sends VERIFY red. If
BUILD then finds no edit to make, the question to a person names the pictures, and their answer reaches the next audit.

PLAN's rule for a change people can see is that a step extends these commands to reach each state it adds, at its
longest and tallest, on the narrowest screen the repository supports, to take a screenshot there and to fail if its
text ends past the screen's edge. [The fixture's check](../tests/fixtures/screens/fit_check.rb) shows one way to measure that.
A ticket that TRIAGE or PLAN marks `ui` goes red if the commands leave no screenshot.

With no `screen_checks` declared, a `ui` ticket asks a person to look at each candidate before its audit, and their
answer is the audit's evidence. `screen_check_paths` names the files that draw a screen, as globs or path prefixes such
as `["panel/**"]`. When it is set and no file changed since the base matches, a ticket marked `ui` gets no such question:
VERIFY goes on, and the verification artifact's `screen_check_provenance` and the journal say why. Paths may be written
from the git root or from the configured package. Without `screen_check_paths`, the question is skipped only
when every changed file is a Ruby test, Markdown under `docs/`, or Ruby under `lib/` whose path does not name a view, as
`lib/panel/` or `lib/report_view.rb` does. Any other file asks it. Pictures stay on the execution host: only their digests
reach Temper or a restored run.

## Implementation notes

`context_writer` in `giraffe.json` names the store that keeps one note for each pull request: what the change
does, the decisions behind it and what it left out. Add an Implementation Notes node before Done to have a run write it:

```json
{"id": "w-notes", "kind": "notes", "name": "Implementation notes", "before": "DONE", "after": []}
```

```json
{"context_writer": {"type": "temper", "context": "+my-team/knowledge"}}
```

| Type | Settings | Behavior |
| --- | --- | --- |
| `temper` | `context`: a Temper context ref | Creates a `research` resource, or updates the one it already wrote for that pull request. Uses the `temper` login of the person running Giraffe. |
| `command` | `argv`: an argument array | Runs the command in the worktree with the note on stdin as JSON (`key`, `title`, `body`, `metadata`). It must print a JSON object with a `ref`, and must update what it wrote before for the same `key`. It gets the same environment as repository checks. |

Naming a context here is the approval to write to it. The human gate for a project's own decisions and requirements
([temper-grounding.md](temper-grounding.md)) is separate and unchanged. Text that matches a secret pattern is redacted
before a note is sent.

## Commands

```sh
bin/giraffe start ENG-123 --config giraffe.json
bin/giraffe start ENG-123 --config giraffe.json --workflow local-development
bin/giraffe start --ticket-file ticket.json --config giraffe.json
bin/giraffe start ENG-123 --config giraffe.json --dry-run
bin/giraffe status /absolute/path/to/run.jsonl
bin/giraffe answer /absolute/path/to/run.jsonl QUESTION_ID 'Your answer'
bin/giraffe approve /absolute/path/to/run.jsonl APPROVAL_ID
bin/giraffe resume /absolute/path/to/run.jsonl
bin/giraffe cancel /absolute/path/to/run.jsonl
bin/giraffe sync /absolute/path/to/run.jsonl
```

Omit `--workflow` to use the configured repository definition. A named workflow
must already exist in this configuration's library. See [Workflow Studio](workflows.md)
for how to list IDs, add required gates and limit a run to local verification.
An approval requires the open approval ID from `status` and a separate `resume`.

Linear reads `LINEAR_API_KEY`. A ticket file contains `id`, `title`, and `description`, and optionally
`url`. `--dry-run` fetches/validates the ticket and configuration and prints the proposed stages and
checks; it creates no run or worktree, makes no model call, and performs no external writes.

When the workflow runs INVESTIGATE, an answer to one of its questions can set the scope for this run. Put each directive on its own line, using the IDs from the TRIAGE brief. For example, `scope choose P1 A` selects alternative A for clause P1, and `scope waive N4 -- Preserve the existing behavior` waives clause N4 with a reason. A declared gap is not a clause: answer a question about one in plain text. Ordinary answers still work. VERIFY audits the chosen alternative with independent evidence and records a waiver with its originating answer ID. The original TRIAGE brief and answer history remain available.

`status` and graph reads use local state without refreshing remote services. An answer is stored
before resuming the asking step in a fresh context. Cancel writes a local request which the active
command supervisor checks; it terminates the subprocess group. Cancellation leaves evidence and
unfinished files for inspection. Cancellation is local to the execution host.

There is one writer per run. Worktree branches include a UUID; pre-existing unrelated branches and
dirty source/worktrees are refused. A killed writer with uncommitted edits pauses for inspection.
Completed commits carry a run/attempt/unit trailer so a restart can recover a commit made just before
its checkpoint. A lost model result retains its full budget reservation. A known successful or failed
structured result records its reported cost. A malformed response or lost process retains the
reservation conservatively. An invalid output, or one the contracts refuse, such as a plan or a mutation
patch, stays billed and is asked for once more with the refusal in the prompt before pausing; both calls count
against the budgets, and a second refusal pauses the run so `resume` can ask again with the latest refusal. Outputs of finished attempts leave the state, whose cap is 1 MB;
a single attempt's outputs past that are refused the same way. A diff past 2 MB reaches a model as a summary of
changed files, which it can read for itself.

BUILD runs each plan assignment in a fresh context, commits its files, then repeats executable checks
and independent review within the configured round limit, checking and reviewing the final fix before
pausing at the limit; resuming a run paused there allows one additional reviewed fix round under a new
`fix-N` ID. A red edge from VERIFY re-enters BUILD as one
fix batch carrying the failed verification, not a replay of the plan. If that batch changes nothing, the run asks a person instead of paying to repeat the same red, and the answer reaches the next audit, so what anything the harness cannot run printed on that candidate can count as evidence. VERIFY runs checks and [screen checks](#screen-checks) again, refuses any
candidate/worktree mutation, and audits acceptance criteria without giving the auditor the plan.
Unmet or unverifiable criteria cannot publish. Changed specs require mutations of existing production
source or view files, never data or config files such as YAML, or extensionless files outside tracked bin/ or exe/ executables; the harness runs each spec unmutated and then mutated in disposable candidate worktrees and
records the command result in the verification artifact. A spec that fails unmutated sends VERIFY red.

Up to four of those specs run at once, each in a checkout of its own: first every spec unmutated, then every mutation.
So `spec_command` has to stand running beside itself. If it needs something outside its checkout, such as a database or
a port, derive the name from the checkout's directory, which is different for each run. The proofs are recorded in the
order the specs were cited. VERIFY also runs up to four `lint` commands at once, so they should only read the checkout.
`checks` and `verify_checks` still run one at a time. With sandboxed checks, a proof can write to its own checkout but
not to another proof's. With `"sandbox_checks": false` nothing keeps them apart.

If the specs cannot run beside each other, because they share one test database or a fixed port, set
`GIRAFFE_PROOF_CONCURRENCY` to `1`. VERIFY then runs the spec proofs, both sides of the regression proof and the
`lint` commands one at a time. Set it in the shell for one run:

```sh
GIRAFFE_PROOF_CONCURRENCY=1 bin/giraffe resume /absolute/path/to/run.jsonl
```

or for the repository, in the configuration's existing `check_env` map, where the value is a string:

```yaml
check_env:
  GIRAFFE_PROOF_CONCURRENCY: "1"
```

The shell wins over `check_env`. The value is how many may run at once, from `1` to `4`; the default is `4`, and a larger
number means `4`. Anything else, such as `0`, `abc` or an empty value, stops VERIFY with an error before its checks run.

VERIFY starts the spec audit's model call together with the acceptance audit's once the checks and screens pass. Only
the model calls overlap. Mutations run after both, and the artifact is what asking in turn would give, whichever call
ends first. If the acceptance audit rejects the candidate, the spec audit's answer is dropped but still paid for: it
gets up to 60 seconds to finish so it is billed at its real cost, and past that it is stopped and keeps its
reservation. The two calls split what is left of `run_budget_usd`, so near the budget, `max_model_calls` or
`max_run_seconds` limits VERIFY asks in turn instead, as it always does with the `scripted` runner.

For reproduced bugs, it executes the new regression spec on the base and candidate, requiring red then
green. The two run at once, and a side that then fails without a failed assertion in its test summary is run again alone,
so that losing a port to the other side is not taken for the bug. If the spec audit already ran the very same command unmutated on the candidate, that result
is used and only the base runs. That needs a `spec_command` without `{line}`, and output with a test summary the
harness reads, such as Minitest's. A candidate without that spec goes red too, and one a `.gitignore` would hide is refused when
reproducing. A spec a clean checkout cannot run, for want of dependencies only the worktree has, also goes red;
BUILD can ask a question about that, and if the same verification failure cause recurs across three consecutive
repair cycles without human intervention, the stop message carries the reason. Answering via `bin/giraffe answer`
resets the recurrence streak and can answer a recorded recurrence stop directly to lift it in the failure ledger
so `bin/giraffe resume` can continue with the answer in hand. A regression spec that loads a file only the candidate adds is red on the base for that
reason alone, which the harness cannot tell from the bug being red. Those proofs are executable evidence,
while the model still judges their meaning and quality.

Publishing pushes the verified clean candidate and uses GitHub's returned repository, PR identity,
head SHA, and draft state. A compare URL is not a PR. Retries reuse a matching existing draft. Running
a ticket through Publish performs that push and draft creation. Tests use temporary bare repositories and fakes.

If publication stops after saving GitHub's response, resume checks the recorded draft
again before closing Publish. This includes a crash between writing the result and
appending its events. The repository, PR number and identity, base and head branches,
and verified commit must still match. The PR must remain open and in draft. If GitHub
is unavailable or the draft has changed, the run pauses. Inspect the existing PR
before retrying. Recovery from a saved response never pushes or creates a second PR.

## Background execution

In [Orca](orca.md), choose **New run**, paste a Linear identifier or link,
pick the workflow and select **Review run**. Confirm the repository, commit,
budget and stopping point before choosing **Start run**. The sidebar uses
the same background controller as the CLI. It pins the reviewed graph and commit.

Start and resume still run in the foreground by default. On macOS and Linux, add
`--background` to let the CLI return as soon as a separate Ruby process owns the
run's writer lock. The launcher validates the config and fetches the ticket first.
The local run and start event are durable before handoff. The writer creates a
new session and closes its connection to the caller before it syncs the initial
records or opens the model runner. It needs the same environment as a foreground
invocation. No network listener, persistent daemon or Orca session is required.

```sh
request=$(ruby -rsecurerandom -e 'print SecureRandom.uuid')
bin/giraffe start ENG-123 --config giraffe.json --background --request-id "$request"
bin/giraffe status /absolute/path/to/run.jsonl
bin/giraffe answer /absolute/path/to/run.jsonl QUESTION_ID 'Your answer' --expected-revision 14 --request-id reply-1
bin/giraffe resume /absolute/path/to/run.jsonl --background --expected-revision 15 --request-id resume-1
```

Use the returned `path` for subsequent commands. Replace example revisions with
the latest `graph.revision` from status. An `accepted` response contains the
run ID, path and request ID. Inspect the journal for the actual outcome, including
a paused run, unanswered questions or a draft PR. No model call follows a dry run.
An idle or crashed writer can be resumed explicitly. A second writer is refused.
The host must stay running. This is local process isolation, with no reboot
supervisor or multi-host lease.

Use a fresh `--request-id` for each logical command and keep it to retry a lost
response. A background invocation generates one if omitted. IDs take 1–128
letters, digits, hyphens or underscores. A start ID is scoped to the runs
directory. Other IDs are scoped to the run. A matching retry returns the same
run without acting again. Changed inputs, including a changed ticket or config,
are rejected. Local `.requests` receipts contain a digest and run identity and
are separate from mirrored checkpoints. If a claim was interrupted, inspect that
run and use a fresh request ID for deliberate recovery. Do not reuse IDs across
restores or delete receipts while clients can retry.

For writes to an existing run, `--expected-revision` rejects stale commands.
The writer checks the latest state under the lock. Cancellation also works
while the writer owns that lock, using a shared state journal lock for its
revision check. Existing callers can omit both flags.

## Local files and live Temper

The local event, artifact, failure, manifest, and state journals are durable first. Every journal
append, artifact, coordinator manifest, question, answer, and status update is then mirrored to Temper
**during execution**, including node starts before a model returns. A Temper outage does not discard
local progress. Journal history itself is the durable retry queue; no separate queue entry can be
lost between writing evidence and scheduling its upload. `sync` and step boundaries reconcile missing
writes and refuse divergent remote history. A live write failure is visible in sync status.

Live runs use their own resource identity (`giraffe_run_id` and `giraffe-live-run`), distinct from
finished-run records. Physical artifact kind names include a schema digest, so different releases
sharing a context do not overwrite each other's shapes. A run records its kind mapping and refuses a
writer using different contracts. Resource creation reconciles a lost response by looking up the run;
ambiguous duplicate resources fail closed. Existing pre-harness store resources are not automatically
migrated to the new identity.

Temper keeps two logical state kinds: `giraffe-harness-live` for current status/questions, and
`giraffe-harness-state` for fully synced recovery checkpoints. A checkpoint names exact log lengths
and coordinator manifest digests. Live data beyond it can be displayed but is not silently adopted
when restoring. Evidence is uploaded before transitions that refer to it, and checkpoint state is
uploaded last. Transition IDs are deterministic, so lost acknowledgements can be retried safely.

```sh
bin/giraffe restore RUN_UUID --context +your-team/giraffe-runs --ticket ENG-123 --destination ./restored-run
```

### Sync errors and safe retry

A Temper failure (including resource creation and data-artifact calls) is classified and recorded in
`.sync.json` and shown as a redacted banner and footer status in the Orca panel, with credentials redacted:

| State | Meaning |
| --- | --- |
| `missing_context` | The configured context does not exist. |
| `access_denied` | You are not authorized for the context. |
| `incomplete_sync` | Some records have not reached Temper yet. |

None of these is shown as a complete run. Retry with `bin/giraffe sync <run.jsonl>` (or **Sync** in Orca).
A retry continues from the local journals, so progress is kept and no record is written twice. Before any
remote write or sync retry, `CurrentDestination` compares the backend's actual destination (`backend.settings`)
against the revision-1 configuration frozen at run start in `.state.jsonl` (`Home#named_by?`); a mismatch
or attempt to convert a local run into a mirrored one is refused before any remote request is made. Editing
`giraffe.json` affects only new runs (existing CLI retries keep using the run's frozen destination, while
Orca disables write controls when `giraffe.json` differs from the run's settings).

### Restoring and inspecting on another machine

An authorized teammate runs `giraffe restore` with the context (command above) into a new directory, then
points Orca's runs directory at it. The original machine's repository and worktree are not required.
`Run.restore` writes `.inspected.json` atomically before installing `.state.jsonl`, marking the restored
run read-only so Orca hides mutating actions (`Resume`, `Cancel`, `Sync`) and refuses any write attempt.
Artifact SHA-256 digests and sizes are checked strictly on restore (failing closed with nothing written on
a mismatch) and again per artifact when Orca observes the run: tampered (`Mismatch`), deleted (`Missing`),
or uncopied binary (`Not stored here`) artifacts are flagged inline in the Evidence tab without hiding
other evidence and are never shown as valid. Explicitly reading an artifact (`Observer::Artifact`) still
strictly verifies its digest and rejects tampered or missing blobs. Restore is refused without access to
the context.

### SQLite backend

SQLite stores a run's records append-only, each with its kind, precedence and correlation, and returns
them in the order they were committed. Nothing is replaced or deleted, and a record written twice after a
lost acknowledgement is read back once. Each commit is one transaction with a busy timeout, so runs
sharing a file wait for each other instead of failing. The database pins a run to this release's
contracts just as Temper does, and refuses a writer or reader using different ones. Restore's own
validation still runs on top, because SQLite enforces none of Temper's shapes.

A run keeps the backend it started with: its configuration is frozen at start, so editing `giraffe.json`
affects only runs started afterwards. A run started before `backend` existed keeps using Temper.

```sh
bin/giraffe restore RUN_ID --database ./giraffe.sqlite3 --ticket ENG-123 --destination ./restored-run
```

Restore takes exactly one of `--context` (Temper) and `--database` (SQLite); both together, or neither,
is refused. A `--database` path that does not exist fails naming the path and creates nothing. The
checkpoint's identity must match: its frozen backend must be the one you restore from, and a SQLite
restore requires its frozen `database` to equal the expanded `--database` path, otherwise restore refuses
with a checkpoint identity mismatch.

Restore validates journals, evidence hashes, sequence continuity, and coordinator manifests before
installing files. Inspecting a restored run does not need the original repository or worktree paths;
resuming work in a relocated worktree on a new machine is not implemented. `"store": "local"` disables
Temper completely for local development: no login and no Temper requests.
Local mode is explicit; a mirrored run does not silently switch its durability promise.

Host file locks prevent concurrent harnesses on that host. There is no distributed lease/fencing or
safe simultaneous multi-host writer. Resuming the same run on two hosts is unsupported.

## Frontend boundary

```sh
bin/giraffe graph /absolute/path/to/run.jsonl
bin/giraffe events /absolute/path/to/run.jsonl --after 12
```

See [graph-api.md](graph-api.md) for the versioned public read model and the intended editing contract.
The [Orca sidebar](orca.md) uses the local observer for a runs directory. A trusted
configuration also enables [local commands](graph-api.md#local-commands). The
coordinator still enforces transitions. The CLI exposes no web server or graph editing.
