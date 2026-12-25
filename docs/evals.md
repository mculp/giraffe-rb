# Pinned-commit A/B bench

`scripts/eval_bench.rb` runs the same tickets under two arms and scores both held-out correctness and discrete step
compliance. Each ticket is pinned to a real commit of this repository, and the tests from the commit that solved it decide
whether a run passed.

The core question this bench answers: **a single agent is non-deterministic and will skip steps**; a discrete-step
factory enforces reproduction, verification, style checks, and scope hygiene on every run.

```sh
ruby scripts/eval_bench.rb --arm-a vanilla-sonnet56-medium --arm-b sonnet56-medium --dry-run
ruby scripts/eval_bench.rb --arm-a self-review --arm-b adversarial-review --dry-run
ruby scripts/eval_bench.rb --arm-a vanilla-sonnet56-medium --arm-b sonnet56-medium --tasks reject_head_branch_name --max-cost-usd 5
ruby scripts/eval_bench.rb --arm-a vanilla-codex-astra --arm-b sonnet56-high --tasks max_run_seconds_resume_flag --max-cost-usd 6
```

A dry run calls no model. It checks that both arms' configurations compile, that every commit resolves, and that each
task's tests run and fail at `base_sha` and pass at `solution_sha`. A load error or timeout counts as neither. It exits 1 if any pin fails. A live run spends real money.

This bench drives whole Giraffe runs and plain single-agent CLI runs on the exact same commits. The older
[`evals/ab_bench`](../evals/ab_bench) calls `claude` directly to compare single prompting techniques, without the harness.
Every trial here ends before a pull request is opened. [The lifecycle bench](lifecycle-bench.md) measures what comes after.

## Arms

### Giraffe presets

| Preset | What differs from the default |
| --- | --- |
| `self-review` | Nothing: PLAN researches the repository, and BUILD asks for its own review of the candidate. |
| `adversarial-review` | A blocking adversarial review node before VERIFY, on top of that. |
| `cheap-research` | INVESTIGATE's three calls run, on `haiku`. Naming a model for the step opts in to it. |
| `deep-investigate` | INVESTIGATE's three calls run, on the default model. |
| `deep-investigate-sonnet56-medium` | Every call runs on `claude-sonnet-5-6[medium]`, with INVESTIGATE's three calls. |
| `inline-research` | The same research as the default, with INVESTIGATE removed from the graph instead of skipped. |
| `sonnet56-medium` | Every call runs on `claude-sonnet-5-6[medium]`. |
| `sonnet56-high` | Every call runs on `claude-sonnet-5-6[high]`. |
| `inline-sonnet56-medium` | As `sonnet56-medium`, with INVESTIGATE removed instead of skipped. |
| `inline-sonnet56-high` | As `sonnet56-high`, with INVESTIGATE removed instead of skipped. |

INVESTIGATE is off by default, so an arm makes its three calls only when it opts in: `workflow.settings.INVESTIGATE`
with `enabled: true` or another option, `models.investigate`, or a node placed `before: "INVESTIGATE"`
([the full contract](workflows.md#research-before-the-plan)). To measure what the step is worth, compare
`deep-investigate-sonnet56-medium` with `sonnet56-medium`. Results recorded for `self-review`, `sonnet56-medium` and
`sonnet56-high` before this default changed include INVESTIGATE's calls, so compare them with the `deep-investigate` arms.

### Vanilla single-agent presets

Plain single-agent arms run `claude -p --output-format stream-json --verbose` or `codex exec --json` directly in the
same isolated `base_sha` checkout, with the exact same ticket prompt (plus standard developer instructions), budget cap,
timeout cap, and sandboxed grader — without any Giraffe workflow engine enforcing discrete steps.

| Preset | Runner | Model | Effort |
| --- | --- | --- | --- |
| `vanilla-sonnet56-medium` | `claude` | `claude-sonnet-5-6` | `medium` |
| `vanilla-sonnet56-high` | `claude` | `claude-sonnet-5-6` | `high` |
| `vanilla-opus56-max` | `claude` | `claude-opus-5-6` | `max` |
| `vanilla-codex-astra` | `codex` | `gpt-6.3-astra` | `high` |

Vanilla Claude arms run inside Claude Code's OS sandbox (`--permission-mode default`, `failIfUnavailable: true`,
`allowUnsandboxedCommands: false`, `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1`) with network domains denied so repository
tests cannot access credentials, the home directory, or the network. Because `codex exec` has no hard budget-cap
CLI flag, live capped benches refuse Codex vanilla arms unless the arm explicitly opts in with
`"allow_uncapped_budget": true`.

An arm can also be a JSON or YAML file. Giraffe arm files hold config overrides (stopping after `VERIFY` so no trial
publishes). Vanilla arm files set `mode: "vanilla"`, `runner: "claude" | "codex"`, `model:`, and optional `effort:`.
No arm may set where the run works, its checks or their environment, or its cost and time limits. Give any path in an
arm file as an absolute path.

## Options

`--suite PATH` (default `evals/ab_suite.json`, 8 pinned commits), `--tasks a,b` or `all`, `--out-dir PATH` (default
`.giraffe/evals/<time>`), `--max-cost-usd` (cap for the whole bench, default 20; the shipped suite allows each trial $3), `--timeout` seconds per trial
(default: the task's), `--repo PATH` (where the pinned commits are; default this checkout), `--unsandboxed-grading`.

A shallow clone does not hold the pinned commits. Run `git fetch --unshallow` first.

## How a trial works

1. A temporary repository is made holding `base_sha` and its history only, so the model cannot read the solution from
   git. The source repository gets no worktree, branch or ref.
2. Either `bin/giraffe start` (Giraffe arms) or `claude`/`codex` directly (vanilla arms) runs the ticket in that
   checkout with scrubbed environment and process-group timeout termination. Both arms get the same checks: git's whitespace
   check, the ticket's test files, and RuboCop and Sandi's offline rules on only the Ruby files changed since
   `base_sha`. Giraffe runs them at BUILD's review and at VERIFY. The vanilla prompt lists the same commands, and says as
   BUILD's does to run targeted tests and never the whole suite.
3. Before overlaying held-out tests, the deterministic step-compliance grader inspects the process trace (`run.jsonl`
   for Giraffe, `vanilla.jsonl` for vanilla) and runs post-run checks on the candidate tree in the macOS sandbox with
   `OPENROUTER_API_KEY` unset:
   - `reproduced_before_fix` — ran a test/repro command before first production edit (`lib/`, `scripts/`, `bin/`).
   - `ran_tests_after_final_edit` — ran a test command after the final edit and saw exit `0`.
   - `ran_lint_or_style` — ran `rubocop` or `sandi` after editing. For Giraffe, that is a check VERIFY recorded. If VERIFY
     paused or ran out of time before it finished, the passing checks it kept for the final BUILD's commit count, and no others.
   - `rubocop_clean` (+ `rubocop_offenses`) — `rubocop` on changed `.rb` files (0 offenses).
   - `sandi_clean` (+ `sandi_offenses`) — deterministic offline Sandi rules on changed `.rb` files (never mutates `.sandi-judgments.json`).
   - `base_tests_clean` — the candidate leaves the repository's tests green (see below).
   - `scope_clean` (+ `changed_files_count`, `unexpected_files`) — no probe/temp files, `.sandi-judgments.json` edits, lockfile churn, or out-of-scope edits. Markdown under
     `docs/`, `prompts/` and `references/` is in scope.
4. The solution's versions of the grade tests are written over the candidate and run in the macOS sandbox. This is
   `passed` (`held_out_tests_passed`).
5. `cleanly_compliant` is `passed && base_tests_clean && rubocop_clean && sandi_clean && ran_tests_after_final_edit && scope_clean`.
   `skipped_steps` lists every discrete step missed on that trial.
6. The journal (`run.jsonl` or `vanilla.jsonl`) and `candidate.patch` are saved under `<out-dir>/trials/<task>-<side>/`,
   and the temporary directory is removed regardless of outcome.

Edits are read from edit tools and from shell commands: redirects, `sed -i`, `cp`, `mv`, `tee`, patches, and Python, Ruby
or Node programs given inline or in a heredoc that open a repository file for writing. Programs that only read are not
edits. File names are followed through a `cd` in the same command. A script saved outside the repository and run later is not followed.

### `base_tests_clean` is not `passed`

`base_tests_clean` asks whether the candidate broke or abandoned the repository's own tests:

- A grade test that `solution_sha` left as it was still holds, so its `base_sha` version runs, whatever the candidate did
  to it.
- A grade test that `solution_sha` changed asserts something the ticket changes. The candidate's own version runs, never
  the obsolete `base_sha` one. It fails if the candidate leaves it red or deletes it.
- Every other test file the candidate added or changed runs too.

`passed` is separate: only `solution_sha`'s tests decide it, and the model never sees them.

## Scorecard

`scorecard.json` and `scorecard.md` report per-trial compliance columns (`Passed`, `Compliant`, `Skipped`, `Repro`,
`Post-Test`, `RuboCop`, `Sandi`, `Scope`, `Status`, `Cost USD`, `Calls/Turns`, `Wall(s)`) and side-by-side summary metrics:
held-out pass rate, cleanly compliant rate, total and average skipped steps per task, most skipped steps, total USD,
cost per passing task, cost per cleanly compliant task (`N/A` when 0 compliant), median wall time, and mean calls/turns.

The scorecard reports **both** the raw pass winner (more passes, then less spend, then shorter median wall time) and
the **step-compliance winner** (more cleanly compliant tasks, then fewer skipped steps, then less spend), calling out
when an arm passed held-out tests while skipping compliance steps.

Once the cap is used up, the remaining trials are recorded as `skipped_budget`. A trial that broke before its journal
could be read is charged its whole allowance. A Claude vanilla trial stopped before its final bill settles what the usage
on its streamed messages comes to and reserves the rest of its allowance. The settled part is a floor, because Claude
stamps that usage before a message is finished.
