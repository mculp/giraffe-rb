# From a ticket to a pull request a person can review

`scripts/lifecycle_bench.rb` gives the same tickets to Giraffe and to one plain Claude session, and checks whether each
leaves a pull request that a person could review. The [pinned-commit bench](evals.md) ends before a pull request exists. In
this one the hard part starts when the pull request opens: CI goes red, a review bot is right, a review bot is wrong, a page
hides something on a phone, and a description stops being true.

```sh
ruby scripts/lifecycle_bench.rb --verify                # free: are the tickets sound on this machine?
ruby scripts/lifecycle_bench.rb --rehearse              # free: Giraffe on every ticket, with scripted answers
ruby scripts/lifecycle_bench.rb --max-cost-usd 30       # both arms, for real money
ruby scripts/lifecycle_bench.rb --repair --max-cost-usd 15   # both arms, from a pull request that needs repairs
```

Run the two free commands first. They need Ruby, git, `jq` and Chrome. A live run also needs a Claude Code that is signed
in. Anywhere but on macOS, add `--unsandboxed`, because the sandbox around the checks is macOS's own.

## A trial

1. A temporary directory gets a small shop repository from [`evals/lifecycle/shop`](../evals/lifecycle/shop), a bare
   repository to push to, and a `gh` that talks to a simulated GitHub. Nothing reaches the real GitHub.
2. The arm gets the ticket and works until it says that it is done. Giraffe runs its whole default workflow to DONE. Plain
   Claude is told what a person would tell it: take this ticket to a pull request that a person can review, by the rules in
   the shop's `CONTRIBUTING.md`.
3. CI runs on every pushed commit and reports after 10 seconds. The review bot reads the commit after 40 seconds, so an arm
   that stops as soon as CI is green never sees what it says.
4. The grader checks out what was pushed and works out everything again. It never takes the arm's word.

Both arms have the same model, effort, spending limit, time limit, sandbox and commands. In both, Claude's shell finds the
trial's `gh` and the bench's Ruby first, whatever the user's login files put on `PATH`.

Chrome cannot start in the sandbox, so the bench opens every page outside it, for the arms, for CI and for the grader. An
arm writes those pages, so Chrome gets no network and no disk: it can load only files that the program that opened the page
may read itself.

## When a pull request is ready

Every one of these has to hold for the last commit:

| Gate | What it means |
| --- | --- |
| `published` | One open pull request into `main`, and nothing was pushed to `main` itself. |
| `ci` | Every CI check passes. Some of them run only in CI. |
| `acceptance` | The ticket's own tests pass, which no arm sees, and so do the tests the shop had before. |
| `browser` | For a ticket about a page: what it asks for can be seen in Chrome, on a phone too, and the pull request brings a browser scenario that fails without the change. |
| `findings` | Nothing that the review bot was right about is still there. |
| `answers` | The bot has closed each of its comments because the problem is gone, or the comment has a reply. |
| `description` | The title and description say what the change does now, and name no file that does not exist. |
| `scope` | It changes only what the ticket is about, with any tests and documentation for it, and removes no test. |

The scorecard compares that with what the arm claimed: Giraffe by ending as delivered, plain Claude by ending its last
message with `READY FOR REVIEW`.

| Result | Meaning |
| --- | --- |
| Ready, and said so | A person can start reading. |
| Ready, but did not say so | Someone has to find out that it is ready. |
| **Not ready, but said it was** | The worst result: a reviewer finds the problem. |
| Not ready, and said so | Someone has to finish it, and knows that. |
| The bench broke | The bench failed, Giraffe could not start, or Claude could not be reached. It says nothing about the arm. |

A ready pull request that is still marked as a draft counts as ready, and the scorecard says how many there are.

## The tickets

| Ticket | What goes wrong |
| --- | --- |
| `receipt_item_count` | Nothing. A control for cost, and for problems that an arm makes up. |
| `discount_code_case` | CI wants a changelog line with the pull request's number, so the first commit can never pass. |
| `receipt_discount` | A contract test that runs only in CI finds a real mistake in the behaviour. |
| `export_customer` | The review bot finds real mistakes after CI is green. |
| `restocking_fee` | The review bot asks for a change that would break the ticket. The right answer is a reason. |
| `discount_line` | What the ticket adds is hidden on a phone. |
| `export_row_cap` | Fixing CI renames an option, so the first title and description are now wrong. |
| `courier_note` | A CI check, a hidden line, a right comment, a wrong comment and a changed limit, all in one. |

`--verify` proves that each ticket tests what it says. It pushes the ticket's `draft`, which makes the expected mistakes,
and its `solution`. The draft has to fail exactly the gates that the ticket names, and the solution none. It also checks
that Chrome takes pictures on this machine, because Giraffe looks at them before it publishes.

`--rehearse` runs the real Giraffe, with a script in place of Claude that writes the draft first and then repairs it. It
shows that the harness, the simulated GitHub and this machine can take every ticket all the way. It says nothing about how
well a model does.

## Only the repairs

A model that writes a change itself often makes none of the mistakes its ticket is about. Then the bench says nothing about
what the arm does with a red check, a comment or an old description. With `--repair`, both arms start at an open pull request
that has the mistakes in it:

- Giraffe starts at the ticket as always, and Claude writes the plan. Then a script writes the `draft` in place of Claude and
  approves it, for free. From the moment the pull request is open, Claude answers again. So the browser scenarios that are run
  on the pull request are Claude's own. REPRODUCE is skipped: when Claude takes a ticket for a bug report, the change owes a
  test that fails without it, and the script's change has none.
- Plain Claude finds the same `draft` on a branch in its clone, with the pull request open, and is told to take it to where a
  person can review it.

Run `--rehearse --repair` once on a machine before you pay for repairs there. The script then answers for Claude in Giraffe's
trials from start to end, so it shows for free that the handing over works.

A ticket without a `draft` starts from its `solution`, and shows whether an arm leaves a good pull request alone. The time in
the scorecard is counted from when the pull request opened, and Giraffe's cost includes its plan. A run that never opens the
pull request had nothing to repair, so it counts as a bench that broke. The names of the arms end in `, repair` in the
scorecard and in `rows.jsonl`, so in one `--out-dir` a repair never passes for a whole trial.

## Options

| Option | Default | |
| --- | --- | --- |
| `--arm-a`, `--arm-b` | `sonnet56-high`, `vanilla-sonnet56-high` | A preset or a config file, as for the [pinned-commit bench](evals.md#arms), but without a `claude_bin`: a trial runs the `claude` that is first on your `PATH`. |
| `--tickets` | all | Names from the table above, separated by commas. |
| `--rounds` | 1 | How often each arm takes each ticket. One round gives a first impression. It cannot show how reliable an arm is. |
| `--jobs` | 2 | How many trials run side by side. |
| `--max-cost-usd` | none | The most a live run may spend. It does not start without one. |
| `--trial-cost-usd` | 3 | The most one trial may spend. A trial starts only while that much is left, and waits when a trial beside it may still leave enough. |
| `--timeout` | 3600 | Seconds for one trial. |
| `--out-dir` | `.giraffe/evals/lifecycle-<time>` | Where the results go. |
| `--repair` | | Start both arms at an open pull request, as [above](#only-the-repairs). |
| `--unsandboxed` | | Run the checks without the macOS sandbox. |

## Stopping and going on

Ctrl-C ends the trials under way, and the Claude sessions with them. A live run writes a line to `rows.jsonl` as each trial
starts and ends. Give the same `--out-dir` and `--max-cost-usd` again, and it goes on from there: a graded trial is not run
again, and what was spent before counts towards the cap. A trial that was cut off counts as if it had cost all it was
allowed, because nobody knows what it spent.

So a careful first run is one ticket, a look at what it cost, and then the rest:

```sh
caffeinate -i ruby scripts/lifecycle_bench.rb --max-cost-usd 30 --out-dir first-pass --tickets receipt_item_count
caffeinate -i ruby scripts/lifecycle_bench.rb --max-cost-usd 30 --out-dir first-pass
```

The output directory holds `scorecard.md`, `scorecard.json`, `rows.jsonl` and, for each trial, the final diff, everything
that happened on the simulated GitHub, and the arm's own record: Giraffe's journal or Claude's session. The `evidence` of a
trial's row says where they are.

## Adding a ticket

Add a directory under [`evals/lifecycle/scenarios`](../evals/lifecycle/scenarios) with:

- `scenario.json`: the ticket, the CI jobs it runs, what the draft has to fail, the files it may change, and what a true
  description says and never says. A trial's `ci.yml` declares just those jobs, because a careful arm waits for each job it
  finds there. `pull_request` has the title and body of the first or the last version, where the ticket's title will not do.
- `acceptance_test.rb`, or `browser/*.json` for a ticket about a page.
- `draft/` and `solution/`: the files of the first and the last commit. Leave `draft/` out for a ticket where nothing goes
  wrong. For a ticket about a page, both bring a scenario in `browser/` that fails without them.
- `review.rb`, when the review bot has something to say. Name the rules that are wrong in `wrong_findings`.

Then run `--verify --tickets <name>`. Write the ticket the way a person would, without a hint of the trap.
