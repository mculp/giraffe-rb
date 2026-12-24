# giraffe

Giraffe takes a Linear ticket through a plan, local verification or a reviewed draft PR. A Ruby harness owns the run. It
runs every required step as code and calls a model only for judgment or for writing code, each call
with a fresh context, a fixed tool list, and a validated output schema. Journals are local and can be mirrored to Temper or SQLite.

- Design: [docs/harness.md](docs/harness.md)
- Knowledge tiers: [docs/knowledge.md](docs/knowledge.md)

## Status

The first executable harness runs through a reviewed draft PR with local journals, live Temper
mirroring, fresh Claude calls, executable verification, and resumable questions. CI/bot/deployment
and cloud/program automation remain separate follow-up stages. A draft PR does not mean DONE.

- [Run it](docs/running.md): configuration, commands, storage, and current limits
- [Giraffe in Orca](docs/orca.md) lets you review and launch a Linear issue, decide approvals, resume or cancel, and inspect run artifacts.
- [Workflow Studio](docs/workflows.md) lets you insert checks, independent reviews, questions and human approvals into a reusable workflow. Each run keeps the graph reviewed at launch.
- [Live graph API](docs/graph-api.md) describes snapshots, events and local commands.
- [The lifecycle bench](docs/lifecycle-bench.md) gives Giraffe and plain Claude the same tickets, and checks whether each leaves a pull request that a person could review.

## Install

Giraffe is the `giraffe-rb` gem, because `giraffe` on RubyGems is another project. Everything
inside is `Giraffe`, and the command is `giraffe`. It isn't published yet, so install it from git:

```ruby
gem "giraffe-rb", git: "https://github.com/mculp/giraffe-rb"
```

`require "giraffe"` and `require "giraffe/rb"` both load it. It needs Ruby 3.4; Bundler installs
its `json_schemer` dependency. The SQLite backend also needs `sqlite3` ([docs/running.md](docs/running.md)).

## Layout

| Path | Holds |
| --- | --- |
| `bin/giraffe`, `lib/giraffe/`, `giraffe-rb.gemspec` | Controller, harness, runners, local store, live Temper sync, and graph read model |
| `plugins/giraffe/` | Orca desktop plugin and offline sample runs |
| `lib/giraffe/workflows/` | Workflow catalog, template validation, scheduling, approvals and progress |
| `prompts/`, `schemas/` | Fresh-context role instructions and validated model outputs |
| `scripts/` | The coordinator, contract, CI, feedback, seed, metrics, run record, and Temper scripts |
| `references/` | The v1 contracts, the coordinator policy, the automated feedback authors, and their docs |
| `tests/` | A shell test per script |
| `evals/` | The graph eval suite with its fixtures and fake Temper, the build suite in `evals/build/`, and the lifecycle bench's shop and tickets in `evals/lifecycle/` |
| `docs/` | The harness design, run records, Temper grounding, and knowledge tiers |

The design's Repository section covers where the harness, runners, and store go.

## Tests

Needs Ruby 3.4, Python 3, and git. Install the runtime dependencies first; install `sqlite3`
separately to exercise the optional SQLite backend.

```sh
bundle install
bin/test
```

The tests use temporary directories and fakes for `gh` and Temper, so they reach no real run
state, GitHub, or Temper. Browser checks skip when Chrome is unavailable. The Orca panel
test also skips when a sandbox denies Chrome's local profile socket. The Orca worker
test skips when the Orca CLI is unavailable. The Activity tests use Node's built-in
test runner and skip when Node is absent. The sandbox's test skips off macOS.
CI (`.github/workflows/test.yml`) runs `bin/test` and `bundle exec sandi` on every PR and every
push to `main`.

New tests should catch failures that lose work, publish unverified changes, corrupt evidence, or
break recovery. Prefer observable outcomes with real temporary Git repositories and executable
checks. Avoid coverage targets and assertions about private methods, incidental JSON formatting,
or exact tool ordering. Scripted tests verify harness behavior; model quality and effective provider
permissions require live probes.

## Design limits

The [sandi](https://github.com/mculp/sandi) gem holds the Ruby to Sandi Metz's rules: at most 100
lines to a class, 5 to a method, 4 parameters, and one constant that an entry point calls methods on.
The code does not meet them yet, so `.sandi-baseline.json` records each file's count and
`bundle exec sandi` exits 1 when a count rises or a file the baseline lacks has an offense. Its
first line is the progress to quote in a PR, and it names the files that improved. The `Gemfile`
pins sandi to a commit and RuboCop to the version the baseline was counted with, so run
`bundle install` first; `bin/test` does not need either, so CI runs `bundle exec sandi` as its own
step. A PR does not have to touch the baseline, which keeps parallel PRs from conflicting. Tighten
it after merges with `bundle exec sandi --update`, which refuses to raise a count without
`--allow-increase`.

## Credentials

Never commit secrets. Giraffe reads credentials only from the environment: the engineer's Claude
Code, `gh`, and Temper logins locally, and the cloud agent's secrets in a VM. `.gitignore` keeps
`.env` files and keys out of git.
