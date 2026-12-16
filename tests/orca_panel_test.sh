#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
exec ruby tests/orca_panel_test.rb
