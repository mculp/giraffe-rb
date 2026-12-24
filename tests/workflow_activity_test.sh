#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if ! command -v node >/dev/null; then
  echo "skip: Node is required for the Activity timeline tests"
  exit 0
fi
node --test tests/workflow_activity.test.mjs plugins/giraffe/bridge.test.mjs plugins/giraffe/panel/gate.test.mjs plugins/giraffe/panel/promote.test.mjs plugins/giraffe/panel/recovery.test.mjs plugins/giraffe/panel/batch_answer.test.mjs plugins/giraffe/panel/studio.test.mjs plugins/giraffe/panel/requirements.test.mjs tests/tool_report.test.mjs
