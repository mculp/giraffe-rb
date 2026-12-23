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

## Arms

### Giraffe presets

| Preset | What differs from the default |
| --- | --- |
| `self-review` | Nothing: BUILD asks for its own review of the candidate. |
| `adversarial-review` | A blocking adversarial review node before VERIFY, on top of that. |
| `cheap-research` | INVESTIGATE runs on `haiku`. |
| `inline-research` | No INVESTIGATE step: PLAN researches the repository. |
| `sonnet56-medium` | Every call runs on `claude-sonnet-5-6[medium]`. |
| `sonnet56-high` | Every call runs on `claude-sonnet-5-6[high]`. |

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

Vanilla Claude arms run inside Claude Code's OS sandbox (`--permission-mode dontAsk`, `failIfUnavailable: true`,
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
`.giraffe/evals/<time>`), `--max-cost-usd` (cap for the whole bench, default 20), `--timeout` seconds per trial
(default: the task's), `--repo PATH` (where the pinned commits are; default this checkout), `--unsandboxed-grading`.

A shallow clone does not hold the pinned commits. Run `git fetch --unshallow` first.

## How a trial works

1. A temporary repository is made holding `base_sha` and its history only, so the model cannot read the solution from
   git. The source repository gets no worktree, branch or ref.
2. Either `bin/giraffe start` (Giraffe arms) or `claude`/`codex` directly (vanilla arms) runs the ticket in that
   checkout with scrubbed environment and process-group timeout termination.
3. Before overlaying held-out tests, the deterministic step-compliance grader inspects the process trace (`run.jsonl`
   for Giraffe, `vanilla.jsonl` for vanilla) and runs post-run checks on the candidate tree in the macOS sandbox with
   `OPENROUTER_API_KEY` unset:
   - `reproduced_before_fix` — ran a test/repro command before first production edit (`lib/`, `scripts/`, `bin/`).
   - `ran_tests_after_final_edit` — ran a test command after the final edit and saw exit `0`.
   - `ran_lint_or_style` — ran `rubocop` or `sandi` after editing.
   - `rubocop_clean` (+ `rubocop_offenses`) — `rubocop` on changed `.rb` files (0 offenses).
   - `sandi_clean` (+ `sandi_offenses`) — deterministic offline Sandi rules on changed `.rb` files (never mutates `.sandi-judgments.json`).
   - `base_tests_clean` — `base_sha` tests and newly added candidate test files pass.
   - `scope_clean` (+ `changed_files_count`, `unexpected_files`) — no probe/temp files, `.sandi-judgments.json` edits, lockfile churn, or out-of-scope edits.
4. The solution's versions of the grade tests are written over the candidate and run in the macOS sandbox. This is
   `passed` (`held_out_tests_passed`).
5. `cleanly_compliant` is `passed && base_tests_clean && rubocop_clean && sandi_clean && ran_tests_after_final_edit && scope_clean`.
   `skipped_steps` lists every discrete step missed on that trial.
6. The journal (`run.jsonl` or `vanilla.jsonl`) and `candidate.patch` are saved under `<out-dir>/trials/<task>-<side>/`,
   and the temporary directory is removed regardless of outcome.

## Scorecard

`scorecard.json` and `scorecard.md` report per-trial compliance columns (`Passed`, `Compliant`, `Skipped`, `Repro`,
`Post-Test`, `RuboCop`, `Sandi`, `Scope`, `Status`, `Cost USD`, `Calls/Turns`, `Wall(s)`) and side-by-side summary metrics:
held-out pass rate, cleanly compliant rate, total and average skipped steps per task, most skipped steps, total USD,
cost per passing task, cost per cleanly compliant task (`N/A` when 0 compliant), median wall time, and mean calls/turns.

The scorecard reports **both** the raw pass winner (more passes, then less spend, then shorter median wall time) and
the **step-compliance winner** (more cleanly compliant tasks, then fewer skipped steps, then less spend), calling out
when an arm passed held-out tests while skipping compliance steps.

Once the cap is used up, the remaining trials are recorded as `skipped_budget`. A trial that broke before its journal
could be read is charged its whole allowance.
