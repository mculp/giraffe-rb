# frozen_string_literal: true

require "json"
require "minitest/autorun"
require "tmpdir"
require_relative "../lib/giraffe/workflows/admission"
require_relative "../scripts/pinned_graph"
require_relative "support/core_call_counter"

class AdmissionCacheTest < Minitest::Test
  RUN_ID = "run-cache-1"

  def test_admission_latest_invalidates_on_same_length_in_place_edit_and_rejects_symlinks
    Dir.mktmpdir("admission-cache-") do |dir|
      journal = File.join(dir, "run.state.jsonl")
      assert_cache_tracks_journal_content(journal)
      assert_refuses_corruption_and_symlinks(journal)
    end
  end

  def test_pinned_graph_with_cache_clears_after_block_and_reuses_within_block
    Dir.mktmpdir("pinned-cache-") do |dir|
      write_state(File.join(dir, "run.state.jsonl"), status: "running")
      assert_pinned_cache_lifetime(File.join(dir, "run.jsonl"))
    end
  end

  private

  def write_state(path, status:)
    row = {"version" => 1, "run_id" => RUN_ID, "revision" => 1, "status" => status, "config" => {}}
    File.write(path, "#{JSON.generate(row)}\n")
  end

  def latest(journal) = Giraffe::Workflows::Admission.latest(journal, id: RUN_ID)

  def assert_cache_tracks_journal_content(journal)
    assert_caches_original_state(journal)
    assert_detects_in_place_edits(journal)
  end

  def assert_caches_original_state(journal)
    write_state(journal, status: "running")
    first = latest(journal)
    second = latest(journal)
    assert_equal "running", first["status"]
    assert_same first, second, "identical journal content should hit the parsed state cache"
  end

  def assert_detects_in_place_edits(journal)
    write_state(journal, status: "stopped")
    assert_equal "stopped", latest(journal)["status"]
  end

  def assert_refuses_corruption_and_symlinks(journal)
    File.write(journal, "{corrupt\n")
    assert_raises(JSON::ParserError) { latest(journal) }
    replace_with_symlink(journal)
    assert_raises(SystemCallError) { latest(journal) }
  end

  def replace_with_symlink(journal)
    target = File.join(File.dirname(journal), "real.state.jsonl")
    write_state(target, status: "running")
    File.delete(journal)
    File.symlink(target, journal)
  end

  def assert_pinned_cache_lifetime(execution_path)
    calls = CoreCallCounter.new(Giraffe::Workflows::Admission, message: :latest)
    calls.record_calls { assert_admission_load_counts(execution_path, calls: calls) }
  end

  def assert_admission_load_counts(execution_path, calls:)
    PrGraph::PinnedGraph.with_cache { 3.times { PrGraph::PinnedGraph.state_for(execution_path, RUN_ID) } }
    assert_equal 1, calls.count, "PinnedGraph.with_cache should load once per journal inside the pass"
    PrGraph::PinnedGraph.state_for(execution_path, RUN_ID)
    assert_equal 2, calls.count, "PinnedGraph.with_cache must clear its thread-local cache on exit"
  end
end
