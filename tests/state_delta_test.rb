# frozen_string_literal: true

require "json"
require "minitest/autorun"
require "securerandom"
require "tmpdir"
require_relative "../lib/giraffe/local_store"
require_relative "../lib/giraffe/observer"
require_relative "../lib/giraffe/run_restore"
require_relative "../lib/giraffe/workflows/admission"
require_relative "../lib/giraffe/workflows/edit"
require_relative "support/core_call_counter"
require_relative "support/observer_run_fixture"

class StateDeltaCodecTest < Minitest::Test
  INVALID_DELTAS = [
    {"_delta_v" => 2}, {"_delta_v" => 1, "unknown" => 1}, {"_delta_v" => 1, "set" => "bad"},
    {"_delta_v" => 1, "delete" => [123]}, {"_delta_v" => 1, "patch" => {"missing" => {"set" => {"a" => 1}}}},
    {"_delta_v" => 1, "patch" => {"runtime" => "not-a-hash"}}, {"_delta_v" => 1, "patch" => {"runtime" => {"extra" => {}}}}
  ].freeze

  def test_round_trip_preserves_nested_mutations_deletions_nils_types_and_reserved_keys
    base = sample_base
    current = base
    sample_mutations(base).each { |target| current = assert_delta_round_trip(current, target: target) }
  end

  def test_falls_back_to_full_snapshot_for_non_string_keys_reserved_marker_or_larger_delta
    base = {"version" => 1, "a" => 1}
    assert_nil Giraffe::StateDelta.encode(base, current: {"version" => 1, "a" => 2, "_delta_v" => 1})
    assert_nil Giraffe::StateDelta.encode(base, current: {version: 1, a: 2})
    full = JSON.generate(base.merge("a" => 2))
    assert_equal full, Giraffe::StateDelta.serialize(base.merge("a" => 2), full_json: full, previous: base, count: 1)
  end

  def test_rejects_corrupt_deltas_without_mutating_base_state
    base = {"version" => 1, "runtime" => {"calls" => {}}}
    INVALID_DELTAS.each { |bad| assert_raises(Giraffe::Error) { Giraffe::StateDelta.apply(base, delta: bad) } }
    assert_raises(Giraffe::Error) { Giraffe::StateDelta.decode_rows([{"_delta_v" => 1, "set" => {"revision" => 2}}]) }
    assert_equal({"version" => 1, "runtime" => {"calls" => {}}}, base)
  end

  def test_delete_runs_before_set_and_deep_copy_isolates_prior_snapshots
    base = {"a" => {"x" => 1, "y" => [1, 2]}, "b" => "keep"}
    applied = Giraffe::StateDelta.apply(base, delta: {"_delta_v" => 1, "set" => {"b" => "replaced"}, "delete" => ["b"], "patch" => {"a" => {"set" => {"z" => 3}}}})
    applied["a"]["y"] << 3
    assert_equal({"a" => {"x" => 1, "y" => [1, 2]}, "b" => "keep"}, base)
    assert_equal "replaced", applied["b"]
  end

  private

  def sample_base
    {"version" => 1, "revision" => 1, "error" => "boom", "extra" => "remove", "count" => 0,
     "items" => [1, 2], "reserved" => {"set" => 1, "patch" => 2, "delete" => 3, "_delta_v" => 9},
     "runtime" => {"calls" => {"c1" => {"state" => "started", "charge" => 1}}, "nested" => {"keep" => true, "drop" => nil}}}
  end

  def sample_mutations(base)
    [type_and_nil_mutation(base), nested_and_reserved_mutation(base),
     *shape_switch_mutations(base)]
  end

  def type_and_nil_mutation(base)
    base.except("extra").merge("revision" => 2, "error" => nil, "added_nil" => nil, "count" => 0.0, "items" => [1, 2.0])
  end

  def nested_and_reserved_mutation(base)
    base.except("extra").merge("revision" => 3, "error" => nil, "items" => [],
                               "reserved" => {"set" => "changed", "patch" => 2, "delete" => 3, "_delta_v" => 9},
                               "runtime" => {"calls" => {"c1" => {"state" => "finished", "charge" => 1.0}}, "nested" => {"keep" => true}})
  end

  def shape_switch_mutations(base)
    cleared = base.except("extra", "runtime")
    [cleared.merge("revision" => 4, "runtime" => "scalar"), cleared.merge("revision" => 5, "runtime" => {"rebuilt" => {}}),
     cleared.merge("revision" => 6, "runtime" => {"rebuilt" => {"k" => nil}}), cleared.merge("revision" => 7, "runtime" => {})]
  end

  def assert_delta_round_trip(before, target:)
    delta = Giraffe::StateDelta.encode(before, current: target)
    decoded = Giraffe::StateDelta.apply(before, delta: JSON.parse(JSON.generate(delta)))
    assert decoded.eql?(target), "expected #{target.inspect}, got #{decoded.inspect}"
    target
  end
end

class StateDeltaJournalTest < Minitest::Test
  private attr_reader :dir, :path, :run_id, :store

  def setup
    @dir = Dir.mktmpdir("giraffe-state-delta-")
    @run_id = SecureRandom.uuid
    @path = File.join(dir, "run.jsonl")
    @store = Giraffe::LocalStore.new(path: path, run_id: run_id)
  end

  def teardown = FileUtils.remove_entry(dir)

  def test_350_revision_realistic_journal_shrinks_dramatically_and_preserves_every_row
    expected = realistic_revisions(350)
    expected.each { |row| store.append_state(row) }
    assert_compression_ratio(expected)
    assert_equal expected, Giraffe::LocalStore.read_states(path)
    assert_equal expected.last, JSON.parse(File.readlines(journal_path).last)
  end

  def test_truncation_rewrite_and_mixed_legacy_journals_replay_cleanly
    write_mixed_journal
    assert_equal [1, 2, 3, 4], store.read_states.map { |row| row["revision"] }
    replace_journal_with_smaller_file
    assert_equal [1], store.read_states.map { |row| row["revision"] }
  end

  def test_content_scan_still_rejects_secrets_and_oversized_materialized_state
    store.append_state(small_row(1))
    assert_raises(Giraffe::UnstorableContent) { store.append_state(small_row(2, extra: {"error" => "token ghp_#{'a' * 36}"})) }
    assert_raises(Giraffe::UnstorableContent) { store.append_state(small_row(2, extra: {"config" => {"pad" => "x" * 1_050_000}})) }
    assert_equal 1, store.read_states.size
  end

  def test_admission_latest_reads_delta_and_mixed_journals_and_rejects_corrupt_deltas
    store.append_state(small_row(1))
    store.append_state(small_row(2, status: "paused"))
    assert_equal 2, Giraffe::Workflows::Admission.latest(journal_path, id: run_id)["revision"]
    File.write(journal_path, "#{JSON.generate('_delta_v' => 1, 'set' => {'revision' => 2})}\n")
    assert_raises(Giraffe::Error) { Giraffe::Workflows::Admission.latest(journal_path, id: run_id) }
  end

  private

  def journal_path = Giraffe::LocalStore.sibling(path, ".state.jsonl")

  def realistic_revisions(count)
    config = {"store" => "local", "workflow_snapshot" => {"steps" => %w[BUILD VERIFY], "blob" => "c" * 60_000}}
    calls = {}
    (1..count).map { |rev| build_realistic_row(rev, count: count, config: config, calls: calls) }
  end

  def build_realistic_row(rev, count:, config:, calls:)
    calls["call-#{rev}"] = {"role" => "build", "state" => "finished", "charge" => rev * 0.01}
    runtime = {"pad" => "r" * 14_000, "calls" => Marshal.load(Marshal.dump(calls))}
    small_row(rev, status: rev == count ? "delivered" : "running", extra: {"config" => config, "runtime" => runtime})
  end

  def small_row(revision, status: "running", extra: {})
    {"version" => 1, "run_id" => run_id, "revision" => revision, "status" => status,
     "created_at" => "2026-12-22T12:00:00Z", "ticket" => {"id" => "GIR-172", "title" => "Compact state"},
     "config" => {"store" => "local", "blob" => "z" * 1024}, "questions" => [], "answers" => {},
     "runtime" => {}, "error" => nil}.merge(extra)
  end

  def assert_compression_ratio(expected)
    raw_bytes = expected.sum { |row| JSON.generate(row).bytesize + 1 }
    assert_size_bounds(raw_bytes: raw_bytes, disk_bytes: File.size(journal_path))
    assert_keyframes(File.readlines(journal_path).map { |line| JSON.parse(line) }, count: expected.size)
  end

  def assert_size_bounds(raw_bytes:, disk_bytes:)
    assert_operator raw_bytes, :>, 25_000_000
    assert_operator disk_bytes, :<, 1_500_000
    assert_operator raw_bytes.to_f / disk_bytes, :>=, 20.0
  end

  def assert_keyframes(parsed, count:)
    refute Giraffe::StateDelta.delta?(parsed[0])
    assert Giraffe::StateDelta.delta?(parsed[1])
    refute Giraffe::StateDelta.delta?(parsed[Giraffe::StateDelta::KEYFRAME_INTERVAL])
    refute Giraffe::StateDelta.delta?(parsed[count - 1])
  end

  def write_mixed_journal
    first, second = small_row(1), small_row(2, status: "paused")
    rows = [first, Giraffe::StateDelta.encode(first, current: second), small_row(3, status: "running")]
    File.write(journal_path, "#{rows.map { |r| JSON.generate(r) }.join("\n")}\n")
    assert_equal 3, store.read_states.size
    store.append_state(small_row(4, status: "paused"))
  end

  def replace_journal_with_smaller_file
    tmp = "#{journal_path}.new"
    File.write(tmp, "#{JSON.generate(small_row(1))}\n")
    File.rename(tmp, journal_path)
  end
end

class StateDeltaIntegrationTest < Minitest::Test
  include ObserverRunFixture

  class MemoryMirror
    attr_reader :checkpoints

    def initialize = @checkpoints = []
    def destination = "memory"
    def read_records(_kind) = []
    def commit_row(_row, kind:) = nil
    def publish_manifest(_name, text:) = nil
    def commit_evidence(*) = nil
    def publish_checkpoint(state, revision:) = checkpoints << [revision, state]
  end

  def test_observer_catalog_and_snapshot_read_in_progress_delta_and_terminal_full_rows
    run = start
    run.update(status: "running", runtime: {"calls" => {"c1" => {"role" => "build", "state" => "started", "charge" => 1.5}}})
    assert_tail_delta_and_catalog(run, delta: true, status: "running")
    run.update(status: "delivered")
    assert_tail_delta_and_catalog(run, delta: false, status: "delivered")
  end

  def test_mirror_sync_workflow_chain_and_restore_handle_delta_encoded_workflow_revisions
    run = prepare_workflow_revision_run
    chain = assert_workflow_keyframes_and_chain(run)
    assert_mirror_sync_chain(run, expected: chain)
    assert_restored_journal_reads_cleanly(run, chain: chain)
  end

  def test_catalog_poll_replays_only_from_the_nearest_keyframe
    run = populate_revisions(start, count: 145)
    parses = CoreCallCounter.new(JSON, message: :parse)
    row = parses.record_calls { Giraffe::Observer.new(root).read["runs"].find { |entry| entry["run_id"] == run.id } }
    assert_equal ["running", 146], [row["status"], row["revision"]]
    assert_equal 46, parses.count
  end

  def test_catalog_poll_handles_multibyte_utf8_across_backward_chunks
    run = start
    run.update(status: "running", runtime: {"note" => "→" * 4000})
    run.update(status: "paused", runtime: {"note" => "→" * 4000, "step" => 2})
    row = Giraffe::Observer.new(root).read["runs"].find { |entry| entry["run_id"] == run.id }
    assert_equal ["paused", 3], [row["status"], row["revision"]]
  end

  private

  def populate_revisions(run, count:)
    count.times { |i| run.update(status: "running", runtime: {"step" => i, "pad" => "p" * 1024}) }
    run
  end

  def assert_tail_delta_and_catalog(run, delta:, status:)
    last = JSON.parse(File.readlines(Giraffe::LocalStore.sibling(run.path, ".state.jsonl")).last)
    assert_equal delta, Giraffe::StateDelta.delta?(last)
    assert_catalog_and_snapshot(run, status: status, reserved: 1.5)
  end

  def assert_catalog_and_snapshot(run, status:, reserved:)
    row = Giraffe::Observer.new(root).read["runs"].find { |entry| entry["run_id"] == run.id }
    assert_equal [status, reserved], [row["status"], row["reserved_usd"]]
    snapshot = Giraffe::Observer.new(root).read(run.id)
    assert_equal [status, run.state["revision"]], [snapshot["run"]["status"], snapshot["run"]["revision"]]
  end

  def prepare_workflow_revision_run
    run = start
    run.update(status: "running")
    add_workflow_edit(run)
    run.update(status: "paused")
    run
  end

  def add_workflow_edit(run)
    proposal = Giraffe::Workflows::Edit.propose({"status" => "running", "snapshot" => run.workflow, "revision" => 1, "attempts" => {}, "events" => []})
    marker = {"id" => 2, "parent_revision_id" => 1, "actor" => "operator", "request_id" => "delta-req-1",
              "insertion_point" => proposal["insertion_point"], "run_id" => run.id}
    run.save!(run.state.merge("workflow_revision" => marker, "config" => run.state["config"].merge("workflow_snapshot" => proposal["snapshot"])))
  end

  def assert_workflow_keyframes_and_chain(run)
    lines = File.readlines(Giraffe::LocalStore.sibling(run.path, ".state.jsonl")).map { |line| JSON.parse(line) }
    refute Giraffe::StateDelta.delta?(lines[2]), "workflow_revision change must write a full keyframe"
    chain = Giraffe::RunState.workflow_chain(Giraffe::LocalStore.read_states(run.path))
    assert_equal [1, 2], chain.map { |entry| entry["id"] }
    chain
  end

  def assert_mirror_sync_chain(run, expected:)
    mirror = MemoryMirror.new
    Giraffe::MirrorSync.new(run.store, mirror: mirror).publish(run.state)
    assert_equal expected, mirror.checkpoints.last.last.dig("runtime", "sync_checkpoint", "workflow_chain")
  end

  def assert_restored_journal_reads_cleanly(run, chain:)
    restored = Giraffe::RunState.restore_rows(run.state.merge("runtime" => {"sync_checkpoint" => {"workflow_chain" => chain}}))
    Dir.mktmpdir("giraffe-delta-restore-") { |target| assert_restored_round_trip(target, run_id: run.id, restored: restored) }
  end

  def assert_restored_round_trip(target, run_id:, restored:)
    restored_path = File.join(target, "run.jsonl")
    restored_store = Giraffe::LocalStore.new(path: restored_path, run_id: run_id)
    restored.each { |row| restored_store.append_state(row) }
    assert_equal restored, Giraffe::LocalStore.read_states(restored_path)
  end
end
