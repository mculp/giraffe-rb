#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
ruby tests/observer_test.rb
ruby tests/observer_artifact_test.rb
