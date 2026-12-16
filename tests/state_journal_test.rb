# frozen_string_literal: true

require "minitest/autorun"
require "securerandom"
require "tmpdir"
require_relative "../lib/giraffe/local_store"
require_relative "../lib/giraffe/observer"

class StateJournalTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir("giraffe-state-journal-")
    @run_id = SecureRandom.uuid
    @path = File.join(@dir, "run.jsonl")
    @store = Giraffe::LocalStore.new(path: @path, run_id: @run_id)
  end

  def teardown = FileUtils.remove_entry(@dir)

  def row(revision, status: "running")
    {"version" => 1, "run_id" => @run_id, "revision" => revision, "status" => status,
     "created_at" => "2026-12-15T12:00:00Z", "ticket" => {"id" => "DEMO-1", "title" => "Example"},
     "config" => {"store" => "local"}, "questions" => [], "answers" => {}, "runtime" => {}}
  end

  def test_repeated_appends_do_not_reparse_prior_snapshots
    parses = 0
    original = JSON.method(:parse)
    JSON.singleton_class.define_method(:parse) do |*args, **kwargs|
      parses += 1
      original.call(*args, **kwargs)
    end

    50.times do |i|
      @store.append_state_after_read do |rows|
        assert_equal i, rows.length
        row(i + 1)
      end
    end

    assert_equal 0, parses, "expected 0 JSON re-parses across 50 sequential appends on the same LocalStore"
    assert_equal 50, @store.read_states.length
    assert_equal 50, Giraffe::RunState.latest(@store.read_states, id: @run_id)["revision"]
    assert_equal 50, Giraffe::LocalStore.read_states(@path).length
  ensure
    JSON.singleton_class.define_method(:parse, original) if original
  end

  def test_mutating_appended_hash_does_not_corrupt_cached_journal_rows
    payload = row(1, status: "running")
    @store.append_state(payload)
    payload["status"] = "mutated"
    assert_equal "running", @store.read_states.first["status"]
  end

  def test_concurrent_writer_appends_are_read_incrementally_and_tamper_reinvalidates_cache
    @store.append_state(row(1))
    second = Giraffe::LocalStore.new(path: @path, run_id: @run_id)
    second.append_state(row(2, status: "paused"))

    seen = nil
    @store.append_state_after_read do |rows|
      seen = rows.map { |r| [r["revision"], r["status"]] }
      row(3, status: "running")
    end
    assert_equal [[1, "running"], [2, "paused"]], seen
    assert_equal 3, @store.read_states.last["revision"]

    state_file = Giraffe::LocalStore.sibling(@path, ".state.jsonl")
    File.write(state_file, "corrupt json\n")
    assert_raises(Giraffe::Error) { @store.read_states }
  end
end
