#!/usr/bin/env bash
# Runs tests/harness_test.rb split across up to GIRAFFE_TEST_JOBS processes (default 4); 1 runs it serially.
set -uo pipefail
cd "$(dirname "$0")/.."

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
