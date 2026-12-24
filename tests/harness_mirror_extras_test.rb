# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "minitest/autorun"
require "securerandom"
require_relative "support/harness_fixture"
require_relative "../lib/giraffe/cost_split"
require_relative "../lib/giraffe/observer"
require_relative "../lib/giraffe/workflows/library"

module MirrorExtrasTestHelpers
  SECRET = "ghp_#{'a' * 36}".freeze
  HOST_AUDIT = "/srv/example/private/audit.json"

  def selector_tools
    {"Selector" => tool_spec(role: "selector", inputs: [], outputs: %w[tests fallback reason]),
     "Runner" => tool_spec(inputs: ["tests"], outputs: ["ran"])}
  end

  def tool_spec(inputs:, outputs:, role: nil)
    {"version" => "1.0", "argv" => ["selector", "--json"], "inputs" => inputs, "outputs" => outputs,
     "capabilities" => {"network" => false, "writes" => false},
     "limits" => {"timeout_seconds" => 30, "max_output_bytes" => 10_000}}.merge(role ? {"role" => role} : {})
  end

  def selector_nodes
    link = {"tests" => {"from" => {"node" => "w-select", "output" => "tests"}}}
    [{"id" => "w-select", "name" => "Select", "kind" => "tool", "tool" => "Selector", "inputs" => {}, "after" => [], "before" => "VERIFY"},
     {"id" => "w-run", "name" => "Run", "kind" => "tool", "tool" => "Runner", "inputs" => link, "after" => ["w-select"], "before" => "VERIFY"}]
  end

  def selector_config(store: "mirrored", backend: "temper", database: nil, nodes: selector_nodes)
    opts = {store: store, backend: backend}.merge(database ? {database: database} : {})
    settings = Giraffe::Config.new(config(**opts).data.merge("workflow_tools" => selector_tools), resolved: true)
    form = Giraffe::Workflows::Compiler::BASE.merge("id" => "local", "scope" => "personal", "version" => 0,
                                                    "name" => "Flow", "finish" => "PUBLISH", "nodes" => nodes)
    settings.pinned(Giraffe::Workflows::Library.new(settings).validate(form))
  end

  def start_selector_run(backend:, db_path: nil)
    Giraffe::Run.start(selector_config(store: "mirrored", backend: backend, database: db_path), ticket: ticket)
  end

  def attach_tool_outputs(run, reason: "selected 400 tests")
    rows = Array.new(400) { |i| {"path" => "test/case_#{i}_test.rb", "reason" => "changed"} }
    sel_id = record_tool_progress(run, node: "w-select", outputs: {"tests" => rows, "fallback" => false, "reason" => reason})
    extra = {"selection" => {"ran" => %w[a b c]}, "finished_at" => Time.now.utc.iso8601(6)}
    [sel_id, record_tool_progress(run, node: "w-run", outputs: {"ran" => %w[a b c]}, extra: extra)]
  end

  def record_tool_progress(run, node:, outputs:, extra: {})
    id = SecureRandom.uuid
    stored = Giraffe::Workflows::ToolStore.store(run.directory, attempt_id: id, outputs: outputs)
    value = stored.merge(extra, "attempt_id" => id, "iteration" => 1, "status" => "completed", "subject" => node_subject(run, node: node))
    run.checkpoint_entry("workflow_progress", key: node, value: value)
    id
  end

  def node_subject(run, node:)
    graph = run.coordinator.recorded_view(verify_blobs: false).fetch("state")
    target = run.workflow["nodes"].find { |entry| entry["id"] == node }
    Giraffe::Workflows::Progress.new(state: run.state, graph: graph).subject(target)
  end

  def call_fixtures(include_secrets:)
    state_note = include_secrets ? "saw #{HOST_AUDIT}" : "ok"
    {"c1" => {"role" => "build", "model" => "m-build", "state" => "finished", "charge" => 0.125, "usage" => {"turns" => 3, "cost_usd" => 0.125}},
     "c2" => {"role" => "audit", "model" => "m-audit", "state" => "failed", "charge" => 0.375, "output" => {"note" => state_note}},
     "c3" => {"role" => "review", "model" => "m-rev", "state" => "started", "charge" => 2.5}}
  end

  def attach_calls(run, include_secrets: false)
    calls = call_fixtures(include_secrets: include_secrets)
    run.checkpoint("calls", value: calls)
    rows = calls.map { |id, entry| entry.merge("call_id" => id) }.tap { |list| list[1]["refused"] = "refused #{SECRET} at #{HOST_AUDIT}" if include_secrets }
    File.write(Giraffe::LocalStore.sibling(run.path, ".calls.jsonl"), rows.map { |row| "#{JSON.generate(row)}\n" }.join, perm: 0o600)
    rows
  end

  def restore_run(run, backend:, db_path: nil, root: File.join(tmp, "restored-#{backend}"))
    where = backend == "sqlite" ? {database: db_path} : {context: "+test/runs"}
    path, = Giraffe::Run.restore(run.id, where: where, destination: File.join(root, run.id), ticket: ticket["id"])
    [root, path]
  end

  def assert_restored_observer(root, run:, expected:)
    catalog = Giraffe::Observer.new(root).read.fetch("runs").find { |row| row["run_id"] == run.id }
    snapshot = Giraffe::Observer.new(root).read(run.id).fetch("run")
    artifact = Giraffe::Observer::Artifact.new(root).read(run.id, artifact_id: expected.fetch(:selector_id))
    assert_cost_fields(catalog: catalog, snapshot: snapshot, expected: expected.fetch(:cost))
    assert_selector_fields(catalog: catalog, snapshot: snapshot, artifact: artifact, expected: expected)
  end

  def assert_cost_fields(catalog:, snapshot:, expected:)
    keys = %w[total_usd settled_usd reserved_usd]
    assert_equal expected.values_at(*keys), catalog.values_at("charged_usd", "settled_usd", "reserved_usd")
    assert_equal expected.values_at(*keys), snapshot.values_at("charged_usd", "settled_usd", "reserved_usd")
  end

  def assert_selector_fields(catalog:, snapshot:, artifact:, expected:)
    reason = expected.fetch(:reason)
    summary = catalog.fetch("selector_summary")
    assert_equal [400, true, false, 3, reason], summary.values_at("total_count", "truncated", "fallback", "ran_count", "reason")
    assert_tool_artifact(snapshot: snapshot, artifact: artifact, selector_id: expected.fetch(:selector_id), reason: reason)
  end

  def assert_tool_artifact(snapshot:, artifact:, selector_id:, reason:)
    sel_node = snapshot.fetch("nodes").find { |node| node["selector"] }
    art = sel_node.fetch("artifacts").last
    assert_equal ["tool_result", "verified", true], [art["family"], art.dig("integrity", "state"), art["preview_available"]]
    assert_equal [selector_id, reason], [artifact["artifact_id"], artifact.dig("content", "outputs", "reason")]
  end

  def assert_restored_files(path, selector_id:, expected_calls:)
    assert_equal 0o600, File.stat(File.join(File.dirname(path), "tool_outputs", "#{selector_id}.json")).mode & 0o777
    calls_file = Giraffe::LocalStore.sibling(path, ".calls.jsonl")
    assert_equal 0o600, File.stat(calls_file).mode & 0o777
    keys = %w[call_id role model state charge]
    assert_equal expected_calls.map { |row| row.values_at(*keys) }, File.readlines(calls_file).map { |line| JSON.parse(line).values_at(*keys) }
  end

  def raw_remote(backend:, db_path:)
    return File.read(ENV.fetch("FAKE_TEMPER_CONTEXT")) if backend == "temper"
    sqlite_select(db_path, sql: "SELECT kind, content FROM records").map(&:last).join("\n")
  end
end

class HarnessMirrorExtrasRoundTripTest < Minitest::Test
  include HarnessFixture
  include MirrorExtrasTestHelpers
  extend HarnessSharding

  def test_sqlite_round_trip_preserves_offloaded_tool_outputs_and_calls_idempotently
    verify_round_trip(backend: "sqlite", db_path: sqlite_path, include_secrets: true)
  end

  def test_temper_round_trip_preserves_offloaded_tool_outputs_and_calls_idempotently
    verify_round_trip(backend: "temper", db_path: nil, include_secrets: true)
  end

  def test_oversized_tool_output_is_skipped_without_failing_sync
    db_path = sqlite_path
    run = start_selector_run(backend: "sqlite", db_path: db_path)
    record_tool_progress(run, node: "w-select", outputs: oversized_outputs)
    assert run.sync["synced"]
    assert_empty remote_store(run, backend: "sqlite", db_path: db_path).read_records(PrGraph::Shapes::TOOL_OUTPUT)
  end

  private

  def oversized_outputs
    rows = Array.new(6000) { |i| {"path" => "test/very_long_path_segment_#{i}_#{'x' * 160}.rb", "reason" => "changed"} }
    {"tests" => rows, "fallback" => false}
  end

  def verify_round_trip(backend:, db_path:, include_secrets:)
    run = start_selector_run(backend: backend, db_path: db_path)
    sel_id, = attach_tool_outputs(run, reason: "bad #{SECRET} at #{HOST_AUDIT}")
    calls = attach_calls(run, include_secrets: include_secrets)
    refute run.state.dig("runtime", "workflow_progress", "w-select").key?("outputs")
    assert_synced_and_restored(run, backend: backend, db_path: db_path, extras: {selector_id: sel_id, calls: calls})
  end

  def assert_synced_and_restored(run, backend:, db_path:, extras:)
    target = extras.merge(backend: backend, db_path: db_path, cost: Giraffe::CostSplit.of(run), reason: "bad [REDACTED] at audit.json")
    assert_idempotent_sync(run, target: target)
    assert_scrubbed(raw_remote(backend: backend, db_path: db_path), db_path: db_path)
    assert_restored_state(run, target: target)
  end

  def assert_idempotent_sync(run, target:)
    assert run.sync["synced"]
    counts = remote_counts(run, target: target)
    assert_equal [2, 3, 1], counts.values_at(:outputs, :calls, :checkpoints)
    2.times { assert run.sync["synced"] }
    assert_equal counts, remote_counts(run, target: target)
  end

  def remote_store(run, backend:, db_path:)
    return remote_of(run) if backend == "temper"
    PrGraph::Store.new(backend: Giraffe::Backends.reader(sqlite_settings(db_path), run_id: run.id, ticket: ticket["id"]), run_id: run.id)
  end

  def remote_counts(run, target:)
    remote = remote_store(run, backend: target[:backend], db_path: target[:db_path])
    {outputs: remote.read_records(PrGraph::Shapes::TOOL_OUTPUT).length,
     calls: remote.read_records(PrGraph::Shapes::CALL_LOG).length,
     checkpoints: remote.read_records(PrGraph::Shapes::HARNESS).count { |row| row["revision"] == run.state["revision"] }}
  end

  def assert_scrubbed(raw, db_path:)
    cleaned = db_path ? raw.gsub(db_path, "DB") : raw
    refute_includes cleaned, SECRET
    refute_includes cleaned, "/srv/example"
    refute_includes cleaned, tmp
  end

  def assert_restored_state(run, target:)
    FileUtils.rm_rf([run.directory, repo])
    root, path = restore_run(run, backend: target[:backend], db_path: target[:db_path])
    assert_equal target[:cost], Giraffe::CostSplit.of(Giraffe::Run.load(path))
    assert_restored_files(path, selector_id: target[:selector_id], expected_calls: target[:calls])
    assert_restored_observer(root, run: run, expected: target)
  end
end

class HarnessMirrorExtrasSafetyTest < Minitest::Test
  include HarnessFixture
  include MirrorExtrasTestHelpers
  extend HarnessSharding

  def test_hydration_rejects_path_traversal_tool_output_names_and_leaves_target_empty
    ["../escape.json", "../../escape.json", "sub/escape.json", ".hidden.json"].each { |name| assert_traversal_rejected(name) }
  end

  def test_hydration_rejects_tampered_or_missing_tool_output_and_call_log_rows
    db_path = sqlite_path
    run = start_selector_run(backend: "sqlite", db_path: db_path)
    sel_id, = attach_tool_outputs(run)
    attach_calls(run) && assert(run.sync["synced"])
    assert_tampered_output_rejected(run, db_path: db_path, name: "#{sel_id}.json") && assert_tampered_call_rejected(run, db_path: db_path)
  end

  def test_duplicate_identical_call_rows_deduplicate_and_placement_puts_event_log_last
    assert_equal ".jsonl", PrGraph::HydrationStage::PLACEMENT.last
    assert_includes PrGraph::HydrationStage::PLACEMENT, "tool_outputs"
    assert_includes PrGraph::HydrationStage::PLACEMENT, ".calls.jsonl"
    assert_duplicate_call_deduplicated
  end

  def test_hydration_stage_directly_rejects_unsafe_tool_output_names
    stage = PrGraph::HydrationStage.new(File.join(tmp, "direct", "run.jsonl"))
    snapshot = PrGraph::HydrationRecords::Snapshot.new(journals: sample_journals, blobs: {}, manifests: {}, tool_outputs: {"../escape.json" => "{}"}, calls: [], state: nil)
    assert_raises(PrGraph::Store::Error) { stage.install(snapshot) { |_path| } }
    refute File.exist?(File.join(tmp, "direct", "escape.json"))
  end

  private

  def sample_journals
    event = {"v" => 1, "run_id" => SecureRandom.uuid, "seq" => 1, "ts" => "2026-10-30T10:00:00Z",
             "session" => "s", "e" => "run_start", "ticket" => "DEMO-1", "entry" => "ticket"}
    {".jsonl" => [event], ".artifacts.jsonl" => [], ".failures.jsonl" => []}
  end

  def assert_traversal_rejected(bad_name)
    id, backend = open_temp_sqlite
    content = {"name" => bad_name, "sha256" => Digest::SHA256.hexdigest("{}"), "text" => "{}"}
    backend.commit(kind: PrGraph::Shapes::TOOL_OUTPUT, content: content, precedence: 0, correlation: id)
    error = assert_raises(PrGraph::Store::Error) { read_extras(backend, id: id) }
    assert_match(/unusable name/, error.message)
  end

  def open_temp_sqlite
    id = SecureRandom.uuid
    [id, sqlite_mirror(sqlite_path, id: id).open!]
  end

  def read_extras(backend, id:)
    PrGraph::HydrationExtras.new(PrGraph::StoreRecords.new(backend: backend, run_id: id)).read(nil)
  end

  def assert_tampered_output_rejected(run, db_path:, name:)
    rows = sqlite_select(db_path, sql: "SELECT id, content FROM records WHERE run_id = ? AND kind = ? ORDER BY id", binds: [run.id, PrGraph::Shapes::TOOL_OUTPUT])
    row_id, raw = rows.find { |_, c| JSON.parse(c)["name"] == name }
    corrupted = JSON.generate(JSON.parse(raw).merge("text" => '{"tampered":true}'))
    assert_restore_fails_and_restores_row(run, db_path: db_path, change: {id: row_id, replacement: corrupted, original: raw})
  end

  def assert_tampered_call_rejected(run, db_path:)
    row_id, raw = sqlite_select(db_path, sql: "SELECT id, content FROM records WHERE run_id = ? AND kind = ? ORDER BY id LIMIT 1", binds: [run.id, PrGraph::Shapes::CALL_LOG]).first
    corrupted = JSON.generate(JSON.parse(raw).tap { |c| c["entry"]["charge"] = 999.0 })
    assert_restore_fails_and_restores_row(run, db_path: db_path, change: {id: row_id, replacement: corrupted, original: raw})
  end

  def assert_restore_fails_and_restores_row(run, db_path:, change:)
    sqlite_exec(db_path, sql: "UPDATE records SET content = ? WHERE id = ?", binds: [change[:replacement], change[:id]])
    dest = File.join(tmp, "bad-#{change[:id]}")
    assert_raises(PrGraph::Store::Error) { Giraffe::Run.restore(run.id, where: {database: db_path}, destination: dest, ticket: ticket["id"]) }
    refute File.exist?(File.join(dest, "run.jsonl"))
    sqlite_exec(db_path, sql: "UPDATE records SET content = ? WHERE id = ?", binds: [change[:original], change[:id]])
  end

  def assert_duplicate_call_deduplicated
    id, backend = open_temp_sqlite
    entry = {"call_id" => "c1", "role" => "build", "charge" => 0.5, "state" => "finished"}
    content = {"seq" => 1, "digest" => Giraffe::MirrorExtras.canonical_digest(entry), "entry" => entry}
    2.times { backend.commit(kind: PrGraph::Shapes::CALL_LOG, content: content, precedence: 1, correlation: id) }
    assert_equal [entry], read_extras(backend, id: id).last
  end
end

class HarnessLegacyExtrasPinTest < Minitest::Test
  include HarnessFixture
  include MirrorExtrasTestHelpers
  extend HarnessSharding

  def test_sqlite_accepts_legacy_pins_without_tool_output_or_call_log_kinds
    [true, false].each { |activity| assert_legacy_sqlite_pin(activity: activity) }
  end

  def test_temper_accepts_legacy_pins_without_declaring_extra_kinds
    [true, false].each { |activity| assert_legacy_temper_pin(activity: activity) }
  end

  def test_legacy_temper_run_with_retained_tool_outputs_still_checkpoints
    run = start_selector_run(backend: "temper")
    attach_tool_outputs(run) && attach_calls(run)
    rewrite_temper_pin(run.id, activity: true)
    assert_legacy_temper_skips_extras(run)
  end

  def test_kind_map_still_rejects_partial_or_mismatched_extra_pins
    current = Giraffe::Backends::KindMap.current
    assert_raises(PrGraph::Store::Error) { reject_sqlite_pin(current.except(PrGraph::Shapes::CALL_LOG)) }
    assert_raises(PrGraph::Store::Error) { reject_sqlite_pin(current.merge(PrGraph::Shapes::TOOL_OUTPUT => "giraffe-run-tool-output-0000000000000000")) }
  end

  private

  def assert_legacy_sqlite_pin(activity:)
    path = sqlite_path
    run = start(store: "mirrored", backend: "sqlite", database: path)
    pin = Giraffe::Backends::KindMap.current(PrGraph::Shapes.build(activity: activity, extras: false))
    sqlite_exec(path, sql: "UPDATE runs SET kind_map = ? WHERE run_id = ?", binds: [JSON.generate(pin), run.id])
    assert_legacy_sync_and_restore(run, where: {database: path}, dest: "legacy-sqlite-#{activity}")
  end

  def assert_legacy_temper_pin(activity:)
    run = Giraffe::Run.start(config(store: "mirrored"), ticket: ticket.merge("id" => "LEGACY-#{activity}"))
    rewrite_temper_pin(run.id, activity: activity)
    assert_legacy_sync_and_restore(run, where: {context: "+test/runs"}, dest: "legacy-temper-#{activity}")
    assert_legacy_temper_refuses_new_kind(run)
  end

  def assert_legacy_sync_and_restore(run, where:, dest:)
    assert Giraffe::Run.load(run.path).sync["synced"]
    restored, = Giraffe::Run.restore(run.id, where: where, destination: File.join(tmp, dest), ticket: ticket["id"])
    assert File.file?(restored)
  end

  def rewrite_temper_pin(run_id, activity:)
    path = ENV.fetch("FAKE_TEMPER_CONTEXT")
    data = JSON.parse(File.read(path))
    row = data["rows"].find { |entry| entry.dig("open_meta", "giraffe_run_id") == run_id }
    row["open_meta"]["giraffe_kind_map"] = Giraffe::Backends::KindMap.current(PrGraph::Shapes.build(activity: activity, extras: false))
    File.write(path, JSON.generate(activity ? data : rewrite_legacy_event_shape(data, activity: activity)))
  end

  def rewrite_legacy_event_shape(data, activity:)
    kind = PrGraph::Shapes::EVENT_LOG
    legacy = Giraffe::Backends::KindMap.previous_event_kind
    current = Giraffe::Backends::KindMap.current.fetch(kind)
    data["shapes"][legacy] = data["shapes"].fetch(current).merge("kind" => legacy, "schema" => PrGraph::Shapes.build(activity: activity, extras: false).fetch(kind))
    data.tap { |doc| doc["artifacts"].each { |record| record["kind"] = legacy if record["kind"] == current } }
  end

  def assert_legacy_temper_refuses_new_kind(run)
    content = {"name" => "a.json", "sha256" => "0" * 64, "text" => "{}"}
    error = assert_raises(PrGraph::Store::Error) { remote_of(run).commit(kind: PrGraph::Shapes::TOOL_OUTPUT, content: content, precedence: 0, correlation: run.id) }
    assert_match(/predates/, error.message)
  end

  def assert_legacy_temper_skips_extras(run)
    assert Giraffe::Run.load(run.path).sync["synced"]
    checkpoint = remote_of(run).latest_checkpoint.dig("runtime", "sync_checkpoint")
    refute checkpoint.key?("tool_outputs") || checkpoint.key?("calls")
    restored, = Giraffe::Run.restore(run.id, where: {context: "+test/runs"}, destination: File.join(tmp, "legacy-extras-ok"), ticket: ticket["id"])
    assert File.file?(restored)
  end

  def reject_sqlite_pin(bad_pin)
    path = sqlite_path
    id = SecureRandom.uuid
    sqlite_mirror(path, id: id).open!
    sqlite_exec(path, sql: "UPDATE runs SET kind_map = ? WHERE run_id = ?", binds: [JSON.generate(bad_pin), id])
    sqlite_mirror(path, id: id).open!
  end
end

class HarnessMirrorExtrasRegressionTest < Minitest::Test
  include HarnessFixture
  include MirrorExtrasTestHelpers
  extend HarnessSharding

  def test_sqlite_resync_at_same_revision_supersedes_pre_upgrade_checkpoint
    path = sqlite_path
    run = start_selector_run(backend: "sqlite", db_path: path)
    sel_id, = attach_tool_outputs(run)
    assert_resync_supersedes_legacy_checkpoint(run, db_path: path, sel_id: sel_id)
  end

  def test_an_approval_that_waited_for_a_scrubbed_tool_stays_current_after_a_restore
    path = sqlite_path
    run = approved_run(path)
    assert_equal %w[completed completed], statuses(run, db_path: path)
  end

  def test_a_superseded_approval_stays_superseded_after_a_restore
    path = sqlite_path
    run = approved_run(path)
    record_tool_progress(run, node: "w-run", outputs: {"ran" => ["d"]})
    assert_equal [nil, nil], statuses(run, db_path: path)
  end

  def test_tampered_output_with_host_path_is_omitted_and_stays_unverified
    path = sqlite_path
    run = start_selector_run(backend: "sqlite", db_path: path)
    sel_id, = attach_tool_outputs(run, reason: "ok")
    assert_tampered_scrubbed_output_omitted(run, db_path: path, sel_id: sel_id)
  end

  def test_scrubbing_colliding_path_keys_and_private_keys_protects_reports
    assert_colliding_path_keys_preserved
    assert_private_key_withheld_from_mirror
  end

  private

  APPROVAL = {"id" => "w-approve", "name" => "Approve", "kind" => "approval", "prompt" => "OK?", "after" => ["w-run"], "before" => "VERIFY"}.freeze

  # A run whose tools reported a host path, which the mirror scrubs, and whose approval came after them.
  def approved_run(path)
    run = Giraffe::Run.start(selector_config(backend: "sqlite", database: path, nodes: selector_nodes + [APPROVAL]), ticket: ticket)
    attach_tool_outputs(run, reason: "at #{HOST_AUDIT}")
    run.tap { approve_after_tools(run) }
  end

  # The approval's status in the run and in a copy restored from its mirror.
  def statuses(run, db_path:) = [run, restored_from(run, db_path: db_path)].map { |item| current_status(item) }

  def approve_after_tools(run)
    value = {"attempt_id" => SecureRandom.uuid, "iteration" => 1, "status" => "completed", "subject" => node_subject(run, node: "w-approve")}
    run.checkpoint_entry("workflow_progress", key: "w-approve", value: value)
  end

  def restored_from(run, db_path:)
    assert run.sync["synced"]
    Giraffe::Run.load(restore_run(run, backend: "sqlite", db_path: db_path).last)
  end

  # The status of the approval's record while its subject still matches, and nil once it is superseded.
  def current_status(run)
    record = run.state.dig("runtime", "workflow_progress", "w-approve")
    record["status"] if record["subject"] == node_subject(run, node: "w-approve")
  end

  def assert_resync_supersedes_legacy_checkpoint(run, db_path:, sel_id:)
    old_cp = {"logs" => {PrGraph::Shapes::EVENT_LOG => run.events.length, PrGraph::Shapes::ARTIFACT_LOG => 0, PrGraph::Shapes::FAILURE_LOG => 0}, "manifests" => {}}
    old_state = run.state.merge("runtime" => run.state.fetch("runtime").merge("sync_checkpoint" => old_cp))
    sqlite_exec(db_path, sql: "INSERT INTO records (run_id, kind, content, precedence, correlation) VALUES (?, ?, ?, ?, ?)",
                binds: [run.id, PrGraph::Shapes::HARNESS, JSON.generate(old_state), run.state["revision"], run.id])
    assert_enriched_checkpoint_restored(run, db_path: db_path, sel_id: sel_id)
  end

  def assert_enriched_checkpoint_restored(run, db_path:, sel_id:)
    assert Giraffe::Run.load(run.path).sync["synced"]
    root, = restore_run(run, backend: "sqlite", db_path: db_path, root: File.join(tmp, "resync-ok"))
    artifact = Giraffe::Observer::Artifact.new(root).read(run.id, artifact_id: sel_id)
    assert_equal sel_id, artifact["artifact_id"]
  end

  def assert_tampered_scrubbed_output_omitted(run, db_path:, sel_id:)
    original_sha = run.state.dig("runtime", "workflow_progress", "w-select", "outputs_sha256")
    File.write(File.join(run.directory, "tool_outputs", "#{sel_id}.json"), JSON.generate("tests" => [], "fallback" => false, "reason" => "tampered at #{HOST_AUDIT}"))
    assert run.sync["synced"]
    verify_tampered_output_not_verified(run, db_path: db_path, sel_id: sel_id, original_sha: original_sha)
  end

  def verify_tampered_output_not_verified(run, db_path:, sel_id:, original_sha:)
    remote = PrGraph::Store.new(backend: Giraffe::Backends.reader(sqlite_settings(db_path), run_id: run.id, ticket: ticket["id"]), run_id: run.id)
    assert_equal original_sha, remote.latest_checkpoint.dig("runtime", "workflow_progress", "w-select", "outputs_sha256")
    root, = restore_run(run, backend: "sqlite", db_path: db_path, root: File.join(tmp, "tampered-omitted"))
    assert_raises(Giraffe::Observer::Artifact::Unavailable) { Giraffe::Observer::Artifact.new(root).read(run.id, artifact_id: sel_id) }
  end

  def assert_colliding_path_keys_preserved
    raw = {"/checkout/api/test.rb" => "api_failed", "/checkout/web/test.rb" => "web_ok", "test.rb" => "lit_passed", "test.rb (redacted 2)" => "lit_suffix"}
    [raw, raw.to_a.reverse.to_h].each { |input| assert_literal_keys_kept(Giraffe::MirrorScrubValues.tree(input)) }
  end

  def assert_literal_keys_kept(scrubbed)
    assert_equal ["lit_passed", "lit_suffix"], scrubbed.values_at("test.rb", "test.rb (redacted 2)")
    assert_equal %w[api_failed lit_passed lit_suffix web_ok], scrubbed.values.sort
    refute_match(%r{/checkout/}, JSON.generate(scrubbed))
  end

  def assert_private_key_withheld_from_mirror
    body = "MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSj" * 2
    pad = Array.new(400) { |i| {"path" => "test/case_#{i}_test.rb", "reason" => "changed"} }
    assert_private_case_withheld({"tests" => pad, "errors" => ["-----BEGIN RSA PRIVATE KEY-----\n#{body}\n-----END RSA PRIVATE KEY-----"]}, marker: body[0, 20], label: "pem")
    assert_private_case_withheld({"tests" => [], "errors" => ["[REDACTED]", "Version: 1", body]}, marker: body[0, 20], label: "split")
  end

  def assert_private_case_withheld(outputs, marker:, label:)
    db_path = File.join(tmp, "priv-#{label}.sqlite3")
    run = start_selector_run(backend: "sqlite", db_path: db_path)
    record_tool_progress(run, node: "w-select", outputs: outputs)
    assert run.sync["synced"]
    refute_includes sqlite_select(db_path, sql: "SELECT content FROM records WHERE run_id = ?", binds: [run.id]).map(&:first).join("\n"), marker
  end
end
