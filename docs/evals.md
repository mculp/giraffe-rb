# Pinned-commit A/B bench

`scripts/eval_bench.rb` runs the same tickets under two Giraffe configurations and says which did better. Each ticket
is pinned to a real commit of this repository, and the tests from the commit that solved it decide whether a run
passed.

```sh
ruby scripts/eval_bench.rb --arm-a self-review --arm-b adversarial-review --dry-run
ruby scripts/eval_bench.rb --arm-a sonnet56-medium --arm-b sonnet56-high --tasks reject_head_branch_name --max-cost-usd 4
```

A dry run calls no model. It checks that both arms' configurations compile, that every commit resolves, and that each
task's tests run and fail at `base_sha` and pass at `solution_sha`. A load error or timeout counts as neither. It exits 1 if any pin fails. A live run spends real money.

This bench drives whole Giraffe runs. The older [`evals/ab_bench`](../evals/ab_bench) calls `claude` directly to
compare single prompting techniques, without the harness.

## Arms

| Preset | What differs from the default |
| --- | --- |
| `self-review` | Nothing: BUILD asks for its own review of the candidate. |
| `adversarial-review` | A blocking adversarial review node before VERIFY, on top of that. |
| `cheap-research` | INVESTIGATE runs on `haiku`. |
| `inline-research` | No INVESTIGATE step: PLAN researches the repository. |
| `sonnet56-medium` | Every call runs on `claude-sonnet-5-6[medium]`. |
| `sonnet56-high` | Every call runs on `claude-sonnet-5-6[high]`. |

An arm can also be a JSON or YAML file of Giraffe config overrides. It may not set where the run works, its checks or
their environment, or its cost and time limits, and every arm stops after VERIFY, so no trial publishes anything. The run's config is
written to a temporary directory, so give any path in an arm file as an absolute path.

## Options

`--suite PATH` (default `evals/ab_suite.json`), `--tasks a,b` or `all`, `--out-dir PATH` (default
`.giraffe/evals/<time>`), `--max-cost-usd` (cap for the whole bench, default 20), `--timeout` seconds per trial
(default: the task's), `--repo PATH` (where the pinned commits are; default this checkout), `--unsandboxed-grading`.

A shallow clone does not hold the pinned commits. Run `git fetch --unshallow` first.

## How a trial works

1. A temporary repository is made holding `base_sha` and its history only, so the model cannot read the solution from
   git. The source repository gets no worktree, branch or ref.
2. `bin/giraffe start` from this checkout runs the ticket there. VERIFY runs the task's tests as they were at
   `base_sha`.
3. The solution's versions of those tests are written over the candidate and run. This is `passed`. They execute code
   the model wrote, so they run as Giraffe's checks do: in the macOS sandbox, without network, credentials or your git settings.
   A host that cannot do that is refused before
   anything is spent. `--unsandboxed-grading` runs them unconfined; use it only on a disposable machine.
4. The run's journal and the candidate's diff are copied to `<out-dir>/trials/<task>-<side>/`, and the temporary
   directory is removed, whether the trial passed, failed, timed out or raised.

## Scorecard

`scorecard.json` and `scorecard.md` hold one row per trial: `passed`, `status`, `settled_usd`, `reserved_usd`,
`model_calls`, `wall_seconds`, `verify_attempts`, `refusals`. `passed` is the solution's tests alone; `status` says
where the run itself ended (`verified`, `paused`, `timeout`, ...). The winner is judged over the tasks both arms produced a run for: more
passes, then less spend (settled plus reserved), then a shorter median wall time. It is one sample per task, so treat a
small difference as noise and repeat the run before acting on it.

Once the cap is used up, the remaining trials are recorded as `skipped_budget`. A trial that broke before its journal
could be read is charged its whole allowance.
