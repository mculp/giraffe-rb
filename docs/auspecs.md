# Select tests with Auspecs

[Auspecs](https://github.com/mculp/auspecs) reads a change and names the checks it can affect.
`giraffe-auspecs-selector` turns its Plan v1 into the selection that a
[registered selector tool](workflows.md#registered-tool-nodes) hands to a linked test node. Any doubt
about the plan runs the full configured test set instead.

## Register it

Install Auspecs on the runner's `PATH` and prepare an audited check inventory using the format Auspecs
documents. Giraffe supplies the selector. Inside a check or workflow tool, the command is

```sh
giraffe-auspecs-selector --config auspex.json --base origin/main
```

In `.giraffe/config.yml`, give each argument its own entry in `argv`. Giraffe executes this array directly.

```yaml
workflow_tools:
  Auspecs:
    version: "1"
    role: selector
    argv: [giraffe-auspecs-selector, --config, auspex.json, --base, origin/main]
    inputs: []
    outputs: [tests, fallback, reason]
    capabilities: {network: false, writes: false}
    limits: {timeout_seconds: 90, max_output_bytes: 200000}
```

Giraffe puts its own `bin` directory first on the child process's `PATH`. It sets `GIRAFFE_ROOT` to the
running engine's directory and `GIRAFFE_RUBY` to its Ruby executable. The selector uses that Ruby and
its `RUBYLIB` in both a checkout and a bundled installation. A project command such as `ruby` still
uses the project's Ruby. No machine-specific path belongs in the registration.

The inventory decides which checks may be left out, so a candidate must not be able to change it. Commit it, or
keep it outside the checkout and give its real absolute path, with no symbolic links in it. An inventory inside the checkout is used only while it is
identical to the one in the base commit. After either side changes it, the full set runs.

Add a tool node for `Auspecs`, and link its `tests` output to the input of your test runner's node.

| Option | Default | Meaning |
| --- | --- | --- |
| `--config FILE` | required | The inventory and policy file. A relative path starts at the checkout's root. |
| `--base REF` | `origin/main` | What the candidate is compared with. |
| `--candidate REF` | `HEAD` | The commit to plan for. It must be the one checked out. |
| `--root DIR` | current directory | Any directory in the candidate's checkout. |
| `--timeout SECONDS` | `60` | How long the planner may take. Keep it below the tool's `timeout_seconds`, so the reason is recorded. |
| `--planner ARG` | `auspecs`, then `auspex`, on `PATH` | The planner's command, one argument at a time. To select the older command explicitly, use `--planner auspex`. |

## What it prints

Refs are resolved to full commit IDs before the planner starts, and the plan has to name the same ones.

```json
{"tests": [{"path": "test/cart_test.rb", "reason": "import lib/cart.rb"}], "fallback": false,
 "reason": "selected 1 test path(s) from 12 audited check(s)"}
```

On a fallback `tests` is empty and `reason` starts with one of the codes below. The linked node then records
`selection_empty` and runs the full set, and the selector's own record keeps the reason. The script exits 0 in
both cases because outputs are kept only for a clean exit.

| Code | When |
| --- | --- |
| `invalid_request` | The script was called with missing or unknown options. |
| `refs_unresolved`, `candidate_stale` | A ref is not a commit here, or the candidate is not checked out. |
| `audit_invalid` | The inventory file is missing, malformed or empty. |
| `audit_changed` | The inventory is inside the checkout and differs from the one in the base commit. |
| `audit_linked` | The inventory is outside the checkout and its path goes through a symbolic link. |
| `node_overrides` | A Node variable such as `NODE_OPTIONS` or `NODE_PATH` is set, so tests may load files the plan cannot see. Only `NODE_ENV` and `NODE_TEST_CONTEXT` are allowed. |
| `planner_unavailable`, `planner_failed`, `planner_limit` | The planner could not start, exited nonzero, or passed its time or output limit. |
| `plan_malformed`, `plan_unsupported` | The output is not a well-formed plan, or its version or mode is unknown. |
| `plan_full` | Auspecs itself chose the full suite. The reason lists its causes. |
| `base_mismatch`, `candidate_mismatch` | The plan was made for other commits, or not for a pinned commit. |
| `inventory_mismatch` | The plan's total or a selected check disagrees with the inventory. |
| `required_missing` | The plan leaves out a check the inventory marks `always`. |
| `selection_empty`, `selection_too_large` | No check is selected, or more than 500 paths are. |
| `selection_unsafe` | A path leaves the checkout, is not a regular file, or has characters a shell would interpret. |
| `adapter_error` | Something unforeseen went wrong. |

The repository's `checks` and `lint` run before the linked test node in every case. The selection cannot remove them.
