#!/usr/bin/env bash
# Runs tests/harness_test.rb split across up to GIRAFFE_TEST_JOBS processes (default 4); 1 runs it serially.
set -uo pipefail
cd "$(dirname "$0")/.."

# bin/test uses the wrapper's Ruby paths to exclude suites it already runs.
harness_suites=(
  "ruby tests/harness_budget_test.rb"
  "ruby tests/harness_build_test.rb"
  "ruby tests/harness_delivery_test.rb"
  "ruby tests/harness_intake_test.rb"
  "ruby tests/harness_mutation_test.rb"
  "ruby tests/harness_publish_test.rb"
  "ruby tests/harness_recovery_test.rb"
  "ruby tests/harness_repro_test.rb"
  "ruby tests/harness_resume_test.rb"
  "ruby tests/harness_sharding_test.rb"
  "ruby tests/harness_sqlite_test.rb"
  "ruby tests/harness_temper_test.rb"
  "ruby tests/harness_verify_test.rb"
  "ruby tests/harness_workflow_test.rb"
  "ruby tests/harness_worktree_test.rb"
)
GIRAFFE_HARNESS_FILES="$(printf '%s\n' "${harness_suites[@]#ruby }")"
export GIRAFFE_HARNESS_FILES

jobs="${GIRAFFE_TEST_JOBS:-4}"
case "$jobs" in '' | *[!0-9]* | 0) jobs=1 ;; esac
if [ "$jobs" -eq 1 ]; then
  exec ruby tests/harness_test.rb
fi

tmp="$(mktemp -d "${TMPDIR:-/tmp}/harness_shards.XXXXXX")"
pids=()
cleanup() {
  trap - EXIT INT TERM
  local s pid
  s=0
  while [ "$s" -lt "${#pids[@]}" ]; do
    pid="${pids[$s]}"
    if [ -n "$pid" ]; then
      kill -TERM "$pid" 2>/dev/null
    fi
    s=$((s + 1))
  done
  s=0
  while [ "$s" -lt "${#pids[@]}" ]; do
    pid="${pids[$s]}"
    if [ -n "$pid" ]; then
      wait "$pid" 2>/dev/null
    fi
    s=$((s + 1))
  done
  rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

shard=0
while [ "$shard" -lt "$jobs" ]; do
  GIRAFFE_TEST_SHARD="$shard/$jobs" ruby tests/harness_test.rb >"$tmp/$shard.out" 2>&1 &
  pids[$shard]="$!"
  shard=$((shard + 1))
done

status=0
shard=0
while [ "$shard" -lt "$jobs" ]; do
  wait "${pids[$shard]}" || status=$?
  pids[$shard]=""
  echo "-- harness shard $shard/$jobs"
  cat "$tmp/$shard.out"
  shard=$((shard + 1))
done
exit "$status"
