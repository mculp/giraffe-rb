# frozen_string_literal: true

require "json"
require "minitest/autorun"
require "tmpdir"
require_relative "../lib/giraffe/workflows/admission"
require_relative "../scripts/pinned_graph"

class AdmissionCacheTest < Minitest::Test
  def sample_row(run_id:, revision: 1, status: "running")
    {
      "version" => 1,
      "run_id" => run_id,
      "revision" => revision,
      "status" => status,
      "config" => {}
    }
  end

  def test_admission_latest_invalidates_on_same_length_in_place_edit_and_rejects_symlinks
    Dir.mktmpdir("admission-cache-") do |dir|
      journal = File.join(dir, "run.state.jsonl")
      run_id = "run-cache-1"
      File.write(journal, "#{JSON.generate(sample_row(run_id: run_id, status: 'running'))}\n")

      first = Giraffe::Workflows::Admission.latest(journal, id: run_id)
      second = Giraffe::Workflows::Admission.latest(journal, id: run_id)
      assert_equal "running", first["status"]
      assert_same first, second, "identical journal content should hit the parsed state cache"

      # Same-byte-length in-place overwrite ("running" -> "stopped") must invalidate immediately.
      File.write(journal, "#{JSON.generate(sample_row(run_id: run_id, status: 'stopped'))}\n")
      updated = Giraffe::Workflows::Admission.latest(journal, id: run_id)
      assert_equal "stopped", updated["status"]

      # Corrupted JSON must still fail closed.
      File.write(journal, "{corrupt\n")
      assert_raises(JSON::ParserError) { Giraffe::Workflows::Admission.latest(journal, id: run_id) }

      # Replacing with a symlink must still fail closed (O_NOFOLLOW).
      target = File.join(dir, "real.state.jsonl")
      File.write(target, "#{JSON.generate(sample_row(run_id: run_id, status: 'running'))}\n")
      File.delete(journal)
      File.symlink(target, journal)
      assert_raises(SystemCallError) { Giraffe::Workflows::Admission.latest(journal, id: run_id) }
    end
  end

  def test_pinned_graph_with_cache_clears_after_block_and_reuses_within_block
    Dir.mktmpdir("pinned-cache-") do |dir|
      exec_path = File.join(dir, "run.jsonl")
      journal = File.join(dir, "run.state.jsonl")
      run_id = "run-cache-2"
      File.write(journal, "#{JSON.generate(sample_row(run_id: run_id, status: 'running'))}\n")

      calls = 0
      original = Giraffe::Workflows::Admission.method(:latest)
      Giraffe::Workflows::Admission.define_singleton_method(:latest) do |path, id:|
        calls += 1
        original.call(path, id: id)
      end
      begin
        PrGraph::PinnedGraph.with_cache do
          3.times { PrGraph::PinnedGraph.state_for(exec_path, run_id) }
        end
        assert_equal 1, calls, "PinnedGraph.with_cache should load once per journal inside the pass"
        PrGraph::PinnedGraph.state_for(exec_path, run_id)
        assert_equal 2, calls, "PinnedGraph.with_cache must clear its thread-local cache on exit"
      ensure
        Giraffe::Workflows::Admission.define_singleton_method(:latest, original)
      end
    end
  end
end
