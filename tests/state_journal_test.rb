# frozen_string_literal: true

require "minitest/autorun"
require "securerandom"
require "tmpdir"
require_relative "../lib/giraffe/local_store"
require_relative "../lib/giraffe/observer"

require_relative "support/core_call_counter"

class StateJournalTest < Minitest::Test
  private attr_reader :dir, :path, :run_id, :store

  def setup
    @dir = Dir.mktmpdir("giraffe-state-journal-")
    @run_id = SecureRandom.uuid
    @path = File.join(dir, "run.jsonl")
    @store = Giraffe::LocalStore.new(path: path, run_id: run_id)
  end

  def teardown = FileUtils.remove_entry(dir)

  def row(revision, status: "running")
    {"version" => 1, "run_id" => run_id, "revision" => revision, "status" => status,
     "created_at" => "2026-12-15T12:00:00Z", "ticket" => {"id" => "DEMO-1", "title" => "Example"},
     "config" => {"store" => "local"}, "questions" => [], "answers" => {}, "runtime" => {}}
  end

  def test_repeated_appends_do_not_reparse_prior_snapshots
    parses = CoreCallCounter.new(JSON, message: :parse)
    parses.record_calls { append_fifty_snapshots }
    assert_equal 0, parses.count, "expected 0 JSON re-parses across 50 sequential appends on the same LocalStore"
    assert_all_appended_snapshots_readable
  end

  private def assert_all_appended_snapshots_readable
    assert_equal 50, store.read_states.length
    assert_equal 50, Giraffe::RunState.latest(store.read_states, id: run_id)["revision"]
    assert_equal 50, Giraffe::LocalStore.read_states(path).length
  end

  private def append_fifty_snapshots
    50.times { |index| store.append_state_after_read { |rows| next_snapshot(rows, index: index) } }
  end

  private def next_snapshot(rows, index:)
    assert_equal index, rows.length
    row(index + 1)
  end

  def test_mutating_appended_hash_does_not_corrupt_cached_journal_rows
    payload = row(1, status: "running")
    store.append_state(payload)
    payload["status"] = "mutated"
    assert_equal "running", store.read_states.first["status"]
  end

  def test_concurrent_writer_appends_are_read_incrementally_and_tamper_reinvalidates_cache
    append_from_two_writers

    assert_incremental_append

    assert_corrupt_journal_is_refused
  end

  private def append_from_two_writers
    store.append_state(row(1))
    second = Giraffe::LocalStore.new(path: path, run_id: run_id)
    second.append_state(row(2, status: "paused"))
  end

  private def assert_incremental_append
    seen = append_and_observe_rows
    assert_equal [[1, "running"], [2, "paused"]], seen
    assert_equal 3, store.read_states.last["revision"]
  end

  private def append_and_observe_rows
    seen = []
    store.append_state_after_read { |rows| observe_then_append(rows, seen: seen) }
    seen
  end

  private def observe_then_append(rows, seen:)
    seen.replace(rows.map { |row| [row["revision"], row["status"]] })
    row(3, status: "running")
  end

  private def assert_corrupt_journal_is_refused
    state_file = Giraffe::LocalStore.sibling(path, ".state.jsonl")
    File.write(state_file, "corrupt json\n")
    assert_raises(Giraffe::Error) { store.read_states }
  end
end
