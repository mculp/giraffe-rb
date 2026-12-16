# frozen_string_literal: true

require_relative "support/harness_fixture"

class HarnessTemperRetriesTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_a_mirror_never_waits_on_a_retry_but_a_reader_does
    waited, mirror = read_waited
    assert_waited(waited: waited, mirror: mirror)
  end

  private def read_waited
    ENV["FAKE_TEMPER_FAIL"] = "resource list"
    waited = {mirror: [], reader: []}
    [waited, mirror_with_clock(RecordingClock.new(waited.fetch(:mirror)))]
  end

  RecordingClock = Data.define(:waits) do
    def sleep(delay) = waits << delay
  end

  private def mirror_with_clock(clock)
    create = Giraffe::Backends::Temper.method(:new)
    factory = ->(**options) { create.call(**options, clock: clock) }
    Giraffe::Backends::Temper.stub(:new, factory) do
      Giraffe::Backends.mirror({"context" => "+test/runs"}, run_id: SecureRandom.uuid, ticket: ticket["id"])
    end
  end

  private def assert_waited(waited:, mirror:)
    reader = Giraffe::Backends.reader({"context" => "+test/runs"}, run_id: SecureRandom.uuid, ticket: ticket["id"],
                                                                    sleeper: ->(delay) { waited[:reader] << delay })
    [mirror, reader].each { |backend| assert_raises(PrGraph::Store::Error) { backend.holds_run? } }
    assert_equal [], waited[:mirror]
    assert_equal [1, 5, 25], waited[:reader]
  end
end

class HarnessLocalStorageTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_a_local_run_makes_no_temper_call_and_needs_no_login
    run = local_storage_start_run
    assert_storage(run)
    assert_equal "This machine", read_run(File.join(tmp, "runs"), id: run.id).dig("storage", "destination")
  end

  private def local_storage_start_run
    ENV["PR_GRAPH_TEMPER_BIN"] = "/not/installed"
    %w[TEMPER_TOKEN TEMPER_API_KEY].each { |name| ENV.delete(name) }
    run = start
    execute(run)
    run
  end

  private def assert_storage(run)
    assert_equal "draft_pr", run.state["status"]
    assert_equal({"mode" => "local", "synced" => false}, run.sync)
    assert_equal 0, temper_calls
    assert_empty held_artifacts
    assert_equal "local", read_run(File.join(tmp, "runs"), id: run.id).dig("storage", "backend")
  end

  def test_an_old_sqlite_run_and_an_old_run_without_a_backend_still_load_and_run_after_giraffe_json_changes
    sqlite, older = local_storage_assert_config
    assert_config_for_old_sqlite_run_and(sqlite)
    assert_open_meta(older)
  end

  private def local_storage_assert_config
    path = sqlite_path
    sqlite = start(store: "mirrored", backend: "sqlite", database: path)
    older = Giraffe::Run.start(Giraffe::Config.new(config(store: "mirrored").data.except("backend")), ticket: ticket.merge("id" => "DEMO-2"))
    refute older.state["config"].key?("backend")
    [sqlite, older]
  end

  private def assert_config_for_old_sqlite_run_and(sqlite)
    File.write(File.join(tmp, "giraffe.json"), JSON.generate(config(store: "local").data))
    loaded = Giraffe::Run.load(sqlite.path)
    execute(loaded)
    assert loaded.sync["synced"]
    assert_equal "sqlite", loaded.state.dig("config", "backend")
  end

  private def assert_open_meta(older)
    assert Giraffe::Run.load(older.path).sync["synced"]
    assert_equal [older.id], JSON.parse(File.read(ENV["FAKE_TEMPER_CONTEXT"]))["rows"].map { |row| row.dig("open_meta", "giraffe_run_id") }
  end

  def test_existing_local_runs_are_unaffected_by_later_storage_configuration
    run, before = read_before
    assert_config_for_existing_local_runs_are(run: run, before: before)
    assert_equal "draft_pr", read_run(File.join(tmp, "runs"), id: run.id)["status"]
  end

  private def read_before
    run = start
    execute(run)
    before = [run.state, run.events, artifact_digests(run.path), File.read(run.path)]
    File.write(File.join(tmp, "giraffe.json"), JSON.generate(config(store: "mirrored", context: "+other/runs").data))
    [run, before]
  end

  private def assert_config_for_existing_local_runs_are(run:, before:)
    loaded = Giraffe::Run.load(run.path)
    assert_equal "local", loaded.state.dig("config", "store")
    assert_equal({"mode" => "local", "synced" => false}, loaded.sync)
    assert_equal before, [loaded.state, loaded.events, artifact_digests(loaded.path), File.read(loaded.path)]
    assert_equal 0, temper_calls
  end
end

class HarnessSyncFailuresTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_missing_context_and_denied_access_get_distinct_codes_and_never_record_credentials
    secret = "s3cretvalue12345"
    {"missing_context" => "context +test/runs not found",
     "access_denied" => "403 forbidden token=#{secret} Authorization: Bearer #{secret}"}.each do |code, message|
      assert_storage_for_missing_context_and_denied(message: message, code: code, secret: secret)
    end
  end

  private def assert_storage_for_missing_context_and_denied(message:, code:, secret:)
    run, status = start_run(message: message, code: code)
    observed = assert_code(status: status, code: code, secret: secret, run: run)
    assert_storage_for_assert_storage_for_missing(code: code, observed: observed)
    assert_empty Dir[File.join(run.directory, "**", "*")].select { |file| File.file?(file) && File.read(file).include?(secret) }
  end

  private def start_run(message:, code:)
    ENV["FAKE_TEMPER_FAIL"] = "resource"
    ENV["FAKE_TEMPER_MESSAGE"] = message
    run = Giraffe::Run.start(config(store: "mirrored"), ticket: ticket.merge("id" => "DEMO-#{code}"))
    status = run.sync
    [run, status]
  end

  private def assert_code(status:, code:, secret:, run:)
    refute status["synced"]
    assert_equal code, status["code"]
    refute_includes JSON.generate(status), secret
    observed = read_run(File.join(tmp, "runs"), id: run.id)
  end

  private def assert_storage_for_assert_storage_for_missing(code:, observed:)
    assert_equal code, observed.dig("storage", "error_code")
    assert observed.dig("storage", "failed")
    refute_equal "synced", observed.dig("storage", "synced")
  end

  def test_an_interrupted_sync_is_visible_and_a_retry_resumes_without_duplicates
    run = sync_failures_assert_synced
    assert_storage_for_interrupted_sync_visible_and(run)
    partial = assert_synced_for_interrupted_sync_visible_and(run)
    sync_failures_assert_events(partial: partial, run: run)
    assert_equal 1, remote_of(run).read_records(PrGraph::Shapes::HARNESS).count { |row| row["revision"] == run.state["revision"] }
  end

  private def sync_failures_assert_synced
    run = start(store: "mirrored")
    assert run.sync["synced"]
    ENV["FAKE_TEMPER_FAIL"] = PrGraph::Shapes::HARNESS
    execute(run)
    run
  end

  private def assert_storage_for_interrupted_sync_visible_and(run)
    refute run.sync["synced"]
    assert_equal "incomplete_sync", run.store.sync_status["code"]
    observed = read_run(File.join(tmp, "runs"), id: run.id)
    assert observed.dig("storage", "failed")
    assert_equal "incomplete_sync", observed.dig("storage", "error_code")
  end

  private def assert_synced_for_interrupted_sync_visible_and(run)
    partial = held_artifacts.length
    assert_operator partial, :>, 0, "records written before the interruption stay in Temper"
    ENV.delete("FAKE_TEMPER_FAIL")
    assert run.sync["synced"]
    partial
  end

  private def sync_failures_assert_events(partial:, run:)
    complete = held_artifacts
    assert_operator complete.length, :>, partial
    2.times { assert run.sync["synced"] }
    assert_equal complete, held_artifacts, "repeated retries add no record"
    assert_equal run.events.length, remote_of(run).read_records(PrGraph::Shapes::EVENT_LOG).flat_map { |row| row["events"] }.length
  end
end

class HarnessSyncDestinationTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_editing_giraffe_json_never_redirects_or_blocks_a_retry
    run = start(store: "mirrored")
    File.write(File.join(repo, "giraffe.json"), JSON.generate(config(store: "mirrored", context: "+other/runs").data.slice("store", "backend", "context")))
    assert Giraffe::Run.load(run.path).sync["synced"], "the frozen context still accepts the run"
    assert run.sync["synced"]
  end

  def test_a_store_pointed_at_another_context_or_mutated_revision_is_refused_before_writing
    run, named, other = read_named
    guard, calls = assert_config_for_store_pointed_at_another(run: run, other: other, named: named)
    sync_destination_assert_error(run: run, other: other, guard: guard)
    calls_before = assert_calls_before(calls: calls, run: run)
    assert_error_for_store_pointed_at_another(run: run, calls_before: calls_before)
  end

  private def read_named
    run = start(store: "mirrored")
    named = ->(context) { Struct.new(:settings).new({"backend" => "temper", "context" => context}) }
    other = named.call("+other/runs")
    [run, named, other]
  end

  private def assert_config_for_store_pointed_at_another(run:, other:, named:)
    guard = Giraffe::CurrentDestination.for_run(run.path, run.id, other, run.state["config"])
    refute guard.call
    assert Giraffe::CurrentDestination.for_run(run.path, run.id, named.call(run.state.dig("config", "context")), run.state["config"]).call
    calls = temper_calls
    [guard, calls]
  end

  private def sync_destination_assert_error(run:, other:, guard:)
    store = Giraffe::LocalStore.new(path: run.path, run_id: run.id, backend: other, guard: guard)
    status = store.sync(run.state)
    refute status["synced"]
    assert_equal "incomplete_sync", status["code"]
    assert_match(/does not match the backend and context frozen at run start/, status["error"])
  end

  private def assert_calls_before(calls:, run:)
    assert_equal calls, temper_calls, "the refused retry made no Temper request"

    # Even if a later state revision attempts to change context, Run.load checks revision 1 and refuses before writing.
    mutated = run.state.merge("revision" => run.state["revision"] + 1, "config" => run.state["config"].merge("context" => "+other/runs"))
    File.open(Giraffe::LocalStore.sibling(run.path, ".state.jsonl"), "a") { |f| f.puts(JSON.generate(mutated)) }
    calls_before = temper_calls
  end

  private def assert_error_for_store_pointed_at_another(run:, calls_before:)
    reloaded_status = Giraffe::Run.load(run.path).sync
    refute reloaded_status["synced"]
    assert_equal "incomplete_sync", reloaded_status["code"]
    assert_match(/does not match the backend and context frozen at run start/, reloaded_status["error"])
    assert_equal calls_before, temper_calls, "mutated revision must never write to another context"
  end
end

class HarnessTemperRestoreTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_a_teammate_restores_the_run_without_the_original_paths_and_digests_match
    run, original = assert_original_for_teammate_restores_run_without
    assert_original_for_teammate_restores_run_without_2(original: original, run: run)
  end

  private def assert_original_for_teammate_restores_run_without
    run, mirrored_raw = assert_synced_for_teammate_restores_run_without
    original = temper_restore_assert_original(mirrored_raw: mirrored_raw, run: run)
    [run, original]
  end

  private def assert_original_for_teammate_restores_run_without_2(original:, run:)
    root, restored = assert_root(original: original, run: run)
    observed = temper_restore_assert_revision(restored: restored, original: original, root: root, run: run)
    assert_inspection(original: original, observed: observed)
    temper_restore_assert_path(observed: observed, run: run, restored: restored)
  end

  private def assert_synced_for_teammate_restores_run_without
    run = start(store: "mirrored")
    execute(run)
    assert run.sync["synced"]
    mirrored_raw = File.read(ENV["FAKE_TEMPER_CONTEXT"])
    [run, mirrored_raw]
  end

  private def temper_restore_assert_original(mirrored_raw:, run:)
    refute_includes mirrored_raw, tmp, "no host temp paths should leak into mirrored Temper records"
    refute_includes mirrored_raw, repo, "no host repo paths should leak into mirrored Temper records"
    original = {digests: artifact_digests(run.path), revision: run.state["revision"], status: run.state["status"],
                workflow: run.workflow, events: run.events.map { |event| event["seq"] },
                candidate: read_run(File.join(tmp, "runs"), id: run.id)["candidate_sha"]}
  end

  private def assert_root(original:, run:)
    refute_empty original[:digests]
    FileUtils.rm_rf([run.directory, repo])
    root = File.join(tmp, "second")
    restored = cli("restore", run.id, "--context", "+test/runs", "--ticket", ticket["id"], "--destination", File.join(root, run.id))
    [root, restored]
  end

  private def temper_restore_assert_revision(restored:, original:, root:, run:)
    assert_equal "restored", restored["status"]
    assert_equal original[:digests], artifact_digests(restored["path"])
    assert_equal original[:revision], restored["revision"]
    observed = read_run(root, id: run.id)
  end

  private def assert_inspection(original:, observed:)
    assert_equal original[:status], observed["status"]
    assert_equal original[:candidate], observed["candidate_sha"]
    assert_equal "unavailable", observed.dig("inspection", "repository")
    assert_equal "unavailable", observed.dig("inspection", "worktree")
    refute_empty integrities(observed)
  end

  private def temper_restore_assert_path(observed:, run:, restored:)
    assert integrities(observed).all? { |verdict| verdict["state"] == "verified" && verdict["run_id"] == run.id }
    refute_match(/#{Regexp.escape(repo)}/, JSON.generate(observed))
    assert Giraffe::Run.inspected?(restored["path"])
  end

  def test_recovery_after_an_interrupted_sync_restores_what_the_original_run_held
    run = assert_synced_for_recovery_interrupted_sync_restores
    digests, restored = assert_synced_with_restore(run)
    temper_restore_assert_seq(digests: digests, restored: restored, run: run)
  end

  private def assert_synced_for_recovery_interrupted_sync_restores
    run = start(store: "mirrored")
    ENV["FAKE_TEMPER_FAIL"] = "data-artifact commit"
    execute(run)
    refute run.sync["synced"]
    run
  end

  private def assert_synced_with_restore(run)
    ENV.delete("FAKE_TEMPER_FAIL")
    assert run.sync["synced"]
    digests = artifact_digests(run.path)
    restored = cli("restore", run.id, "--context", "+test/runs", "--ticket", ticket["id"], "--destination", File.join(tmp, "second", run.id))
    [digests, restored]
  end

  private def temper_restore_assert_seq(digests:, restored:, run:)
    assert_equal digests, artifact_digests(restored["path"])
    assert_equal run.state["revision"], restored["revision"]
    assert_equal run.events.map { |event| event["seq"] }, Giraffe::LocalStore.new(path: restored["path"], run_id: run.id).event_log.read(restored["path"]).map { |event| event["seq"] }
  end
end

class HarnessRestoreEvidenceTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_a_tampered_or_missing_artifact_is_refused_on_restore_and_flagged_per_artifact_when_read
    run, destination = assert_destination_for_tampered_or_missing_artifact
    assert_destination_for_tampered_or_missing_artifact_2(run: run, destination: destination)
  end

  private def assert_destination_for_tampered_or_missing_artifact
    run, data = assert_synced_for_tampered_or_missing_artifact
    destination = restore_evidence_read_destination(data: data, run: run)
    [run, destination]
  end

  private def assert_destination_for_tampered_or_missing_artifact_2(run:, destination:)
    tampered_row, missing_row, intact_row = assert_tampered_row(run: run, destination: destination)
    all_artifacts = restore_evidence_assert_nodes(run: run, tampered_row: tampered_row, missing_row: missing_row)
    assert_preview_available(all_artifacts: all_artifacts, tampered_row: tampered_row, missing_row: missing_row)
    reader = assert_integrity(all_artifacts: all_artifacts, intact_row: intact_row, run: run, tampered_row: tampered_row)
    assert_artifact_id(reader: reader, run: run, missing_row: missing_row, intact_row: intact_row)
  end

  private def assert_synced_for_tampered_or_missing_artifact
    run = start(store: "mirrored")
    execute(run)
    assert run.sync["synced"]
    data = JSON.parse(File.read(ENV["FAKE_TEMPER_CONTEXT"]))
    [run, data]
  end

  private def restore_evidence_read_destination(data:, run:)
    held = data["artifacts"].find { |artifact| artifact["content"].is_a?(Hash) && artifact["content"]["content"].is_a?(String) }
    held["content"]["content"] += "tampered"
    File.write(ENV["FAKE_TEMPER_CONTEXT"], JSON.generate(data))
    destination = File.join(tmp, "second", run.id)
  end

  private def assert_tampered_row(run:, destination:)
    refute_empty cli_failure("restore", run.id, "--context", "+test/runs", "--ticket", ticket["id"], "--destination", destination)
    assert_empty Dir.glob(File.join(destination, "**", "*")).select { |file| File.file?(file) }, "nothing is written for a mismatched artifact"

    # Per-artifact observation: tampering one blob and deleting another must NOT wipe out nodes or crash Observer.
    rows = File.readlines(Giraffe::LocalStore.sibling(run.path, ".artifacts.jsonl")).map { |line| JSON.parse(line) }.select { |entry| entry["e"] == "artifact" }
    tampered_row, missing_row, intact_row = rows[0], rows[1], rows[2]
    [tampered_row, missing_row, intact_row]
  end

  private def restore_evidence_assert_nodes(run:, tampered_row:, missing_row:)
    File.open(File.join(run.directory, tampered_row["content_ref"]), "a") { |file| file.write("tampered") }
    File.delete(File.join(run.directory, missing_row["content_ref"]))
    observed = read_run(File.join(tmp, "runs"), id: run.id)
    refute_empty observed["nodes"]
    all_artifacts = observed["nodes"].flat_map { |node| node["artifacts"] }.to_h { |item| [item["artifact_id"], item] }
  end

  private def assert_preview_available(all_artifacts:, tampered_row:, missing_row:)
    assert_equal "mismatch", all_artifacts.fetch(tampered_row["artifact_id"]).dig("integrity", "state")
    assert all_artifacts.fetch(tampered_row["artifact_id"]).dig("integrity", "actual_sha256")
    assert_equal false, all_artifacts.fetch(tampered_row["artifact_id"])["preview_available"]
    assert_equal "missing", all_artifacts.fetch(missing_row["artifact_id"]).dig("integrity", "state")
    assert_equal false, all_artifacts.fetch(missing_row["artifact_id"])["preview_available"]
  end

  private def assert_integrity(all_artifacts:, intact_row:, run:, tampered_row:)
    assert_equal "verified", all_artifacts.fetch(intact_row["artifact_id"]).dig("integrity", "state")

    # Explicit read remains strict for tampered and missing blobs, while intact blobs remain readable.
    reader = Giraffe::Observer::Artifact.new(File.join(tmp, "runs"))
    assert_raises(Giraffe::Observer::Artifact::Unavailable) { reader.read(run.id, artifact_id: tampered_row["artifact_id"]) }
    reader
  end

  private def assert_artifact_id(reader:, run:, missing_row:, intact_row:)
    assert_raises(Giraffe::Observer::Artifact::Unavailable) { reader.read(run.id, artifact_id: missing_row["artifact_id"]) }
    assert_equal intact_row["artifact_id"], reader.read(run.id, artifact_id: intact_row["artifact_id"])["artifact_id"]
  end

  def test_a_run_from_another_context_cannot_be_restored
    run, destination = assert_synced_for_run_from_another_context
    assert_destination(run: run, destination: destination)
    assert_destination_for_run_from_another_context(run: run, destination: destination)
  end

  private def assert_synced_for_run_from_another_context
    run = start(store: "mirrored")
    execute(run)
    assert run.sync["synced"]
    destination = File.join(tmp, "second", run.id)
    [run, destination]
  end

  private def assert_destination(run:, destination:)
    refute_empty cli_failure("restore", run.id, "--context", "+other/runs", "--ticket", ticket["id"], "--destination", destination)
    refute File.exist?(File.join(destination, "run.jsonl"))
    data = JSON.parse(File.read(ENV["FAKE_TEMPER_CONTEXT"]))
    data["rows"].each { |row| row["open_meta"]["giraffe_run_id"] = SecureRandom.uuid }
    File.write(ENV["FAKE_TEMPER_CONTEXT"], JSON.generate(data))
  end

  private def assert_destination_for_run_from_another_context(run:, destination:)
    refute_empty cli_failure("restore", run.id, "--context", "+test/runs", "--ticket", ticket["id"], "--destination", destination)
    refute File.exist?(File.join(destination, "run.jsonl"))
  end
end

class HarnessLegacyMirrorScrubTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_upgrading_a_pre_scrub_mirror_reconciles_legacy_manifests_and_checkpoints
    run, raw_manifests, data = assert_raw_manifests_for_upgrading_pre_scrub_mirror
    data["artifacts"].each do |entry|
      prepare_entry(entry: entry, raw_manifests: raw_manifests, run: run)
    end
    assert_upgrading_pre_scrub(data: data, run: run)
  end

  private def prepare_entry(entry:, raw_manifests:, run:)
    content = entry["content"]
    return unless content.is_a?(Hash)
    return content["text"] = raw_manifests.fetch(content["name"]) if raw_manifests.key?(content["name"])
    return unless content["run_id"] == run.id && content.dig("runtime", "sync_checkpoint")
    entry["content"] = legacy_checkpoint(content, manifests: raw_manifests, run: run)
  end

  private def legacy_checkpoint(content, manifests:, run:)
    digests = manifests.transform_values { |text| Digest::SHA256.hexdigest(text) }
    checkpoint = content["runtime"]["sync_checkpoint"].merge("manifests" => digests)
    run.state.merge("runtime" => run.state.fetch("runtime").merge("sync_checkpoint" => checkpoint))
  end

  private def assert_raw_manifests_for_upgrading_pre_scrub_mirror
    run = assert_synced_for_upgrading_pre_scrub_mirror

    # Simulate a pre-PR mirror that stored unsanitized coordinator manifests and an unsanitized checkpoint.
    raw_manifests, data = assert_raw_manifests(run)
    [run, raw_manifests, data]
  end

  private def assert_upgrading_pre_scrub(data:, run:)
    before_checkpoints = assert_synced_for_upgrading_pre_scrub_mirror_2(data: data, run: run)

    # Advancing the run publishes a new checkpoint referencing the legacy remote manifest digests and restores cleanly.
    restored = assert_synced_with_paused(run: run, before_checkpoints: before_checkpoints)
    data, lease_entry = assert_revision_for_upgrading_pre_scrub_mirror(restored: restored, run: run)
    conflict = read_conflict(lease_entry: lease_entry, data: data, run: run)
    assert_error_for_upgrading_pre_scrub_mirror(conflict)
  end

  private def assert_synced_for_upgrading_pre_scrub_mirror
    run = start(store: "mirrored")
    execute(run)
    assert run.sync["synced"]
    run
  end

  private def assert_raw_manifests(run)
    raw_manifests = Dir.glob(Giraffe::LocalStore.sibling(run.path, ".coordinator/*.json")).sort
                       .to_h { |file| [File.basename(file), File.read(file)] }
    assert raw_manifests.values.any? { |text| text.include?(run.directory) }, "local coordinator leases hold real worktree paths"
    data = JSON.parse(File.read(ENV["FAKE_TEMPER_CONTEXT"]))
    [raw_manifests, data]
  end

  private def assert_synced_for_upgrading_pre_scrub_mirror_2(data:, run:)
    File.write(ENV["FAKE_TEMPER_CONTEXT"], JSON.generate(data))
    before_checkpoints = remote_of(run).read_records(PrGraph::Shapes::HARNESS).length

    # Retrying sync at the same revision accepts legacy records without appending a competing checkpoint.
    assert run.sync["synced"]
    assert_equal before_checkpoints, remote_of(run).read_records(PrGraph::Shapes::HARNESS).length
    before_checkpoints
  end

  private def assert_synced_with_paused(run:, before_checkpoints:)
    run.update(status: "paused")
    assert run.sync["synced"]
    assert_equal before_checkpoints + 1, remote_of(run).read_records(PrGraph::Shapes::HARNESS).length
    restored = cli("restore", run.id, "--context", "+test/runs", "--ticket", ticket["id"], "--destination", File.join(tmp, "upgraded", run.id))
  end

  private def assert_revision_for_upgrading_pre_scrub_mirror(restored:, run:)
    assert_equal "restored", restored["status"]
    assert_equal run.state["revision"], restored["revision"]

    # A remote manifest altered in a non-path field is still rejected as a conflict.
    data = JSON.parse(File.read(ENV["FAKE_TEMPER_CONTEXT"]))
    lease_entry = data["artifacts"].find { |entry| entry["content"].is_a?(Hash) && entry["content"]["name"]&.end_with?(".lease.json") }
    [data, lease_entry]
  end

  private def read_conflict(lease_entry:, data:, run:)
    tampered = JSON.parse(lease_entry["content"]["text"]).merge("authority" => "tampered")
    lease_entry["content"]["text"] = "#{JSON.pretty_generate(tampered)}\n"
    File.write(ENV["FAKE_TEMPER_CONTEXT"], JSON.generate(data))
    conflict = run.sync
  end

  private def assert_error_for_upgrading_pre_scrub_mirror(conflict)
    refute conflict["synced"]
    assert_match(/different coordinator manifest/, conflict["error"])
  end
end

class HarnessLiveMirrorTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_live_temper_updates_before_step_completion
    run, remote = assert_remote
    assert_phase(run: run, remote: remote)
  end

  private def assert_remote
    run = start(store: "mirrored")
    remote = remote_of(run)
    events = remote.read_records(PrGraph::Shapes::EVENT_LOG).flat_map { |row| row["events"] }
    assert_equal "run_start", events.first["e"]
    [run, remote]
  end

  private def assert_phase(run:, remote:)
    run.coordinator.start("TRIAGE")
    events = remote.read_records(PrGraph::Shapes::EVENT_LOG).flat_map { |row| row["events"] }
    assert_equal "start", events.last["phase"], "node start must reach Temper while the attempt is open"
    assert remote.read_records("giraffe-harness-live").any?
    assert_empty remote.read_records(PrGraph::Shapes::HARNESS), "live progress is separate from complete recovery checkpoints"
  end

  def test_temper_outage_preserves_local_run_then_syncs_without_duplicates
    run = assert_synced_for_temper_outage_preserves_local
    assert_synced_for_temper_outage_preserves_local_2(run)
    assert_synced_for_temper_outage_preserves_local_3(run)
  end

  private def assert_synced_for_temper_outage_preserves_local
    ENV["FAKE_TEMPER_FAIL"] = "resource"
    run = start(store: "mirrored")
    assert_equal "run_start", run.events.first["e"]
    refute run.sync["synced"]
    run
  end

  private def assert_synced_for_temper_outage_preserves_local_2(run)
    remote_of(run)
    assert_raises(PrGraph::Store::Error) { remote_backend.holds_run? }
    assert_equal [1, 5, 25], remote_waits
    ENV.delete("FAKE_TEMPER_FAIL")
    assert run.sync["synced"]
  end

  private def assert_synced_for_temper_outage_preserves_local_3(run)
    assert run.sync["synced"]
    remote = remote_of(run)
    assert_equal 1, remote.read_records(PrGraph::Shapes::EVENT_LOG).length
    assert_equal 1, remote.read_records(PrGraph::Shapes::HARNESS).length
  end
end

class HarnessCompleteCheckpointTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_mirrored_run_restores_only_last_complete_checkpoint
    remote = assert_synced_for_mirrored_run_restores_only
    assert_remote_for_mirrored_run_restores_only(remote)
  end

  private def assert_synced_for_mirrored_run_restores_only
    run = start(store: "mirrored")
    assert run.sync["synced"]
    run.coordinator.start("TRIAGE")
    remote = remote_of(run)
  end

  private def assert_remote_for_mirrored_run_restores_only(remote)
    target = File.join(tmp, "restored/run.jsonl")
    remote.hydrate(target)
    events = PrGraph::EventLog.new.read(target)
    assert_equal 1, events.length, "live in-flight start is visible remotely but outside the recovery checkpoint"
    assert_equal "run_start", events.first["e"]
  end

  def test_local_run_has_no_temper_dependency
    ENV["PR_GRAPH_TEMPER_BIN"] = "/not/installed"
    run = start
    execute(run)
    assert_equal "draft_pr", run.state["status"]
    refute File.exist?(ENV["FAKE_TEMPER_LOG"])
  end
end

class HarnessLiveResourceTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_live_resource_identity_and_versioned_shapes_do_not_collide_with_finished_records
    data, row = assert_open_meta_for_live_resource_identity_and
    assert_shapes(row: row, data: data)
  end

  private def assert_open_meta_for_live_resource_identity_and
    run = start(store: "mirrored")
    data = JSON.parse(File.read(ENV["FAKE_TEMPER_CONTEXT"]))
    row = data["rows"].find { |entry| entry.dig("open_meta", "giraffe_run_id") == run.id }
    refute row.fetch("open_meta").key?("pr_graph_run")
    [data, row]
  end

  private def assert_shapes(row:, data:)
    map = row.dig("open_meta", "giraffe_kind_map")
    assert_match(/giraffe-run-event-log-[0-9a-f]{16}\z/, map[PrGraph::Shapes::EVENT_LOG])
    assert data.fetch("shapes").key?(map[PrGraph::Shapes::EVENT_LOG])
    refute data.fetch("shapes").key?(PrGraph::Shapes::EVENT_LOG)
  end

  def test_temper_activity_round_trips_with_a_pre_activity_schema_pin
    run, path, data = live_resource_read_path
    kind, legacy, old_shape = read_kind_for_temper_activity_round_trips(data: data, path: path)

    run = assert_path_for_temper_activity_round_trips(run: run, path: path, old_shape: old_shape, legacy: legacy)
    assert_equal run.events, remote_of(run).read_records(kind).flat_map { |record| record.fetch("events") }
  end

  private def read_kind_for_temper_activity_round_trips(data:, path:)
    kind, map, current = read_kind(data)
    legacy, old_shape = read_legacy(map: map, kind: kind, data: data, current: current)
    live_resource_write_fixture(data: data, current: current, legacy: legacy, path: path)
    [kind, legacy, old_shape]
  end

  private def assert_path_for_temper_activity_round_trips(run:, path:, old_shape:, legacy:)
    run = assert_synced_for_temper_activity_round_trips(run)
    assert_shapes_for_temper_activity_round_trips(path: path, old_shape: old_shape, legacy: legacy)
    run
  end

  private def live_resource_read_path
    run = start(store: "mirrored")
    path = ENV.fetch("FAKE_TEMPER_CONTEXT")
    data = JSON.parse(File.read(path))
    [run, path, data]
  end

  private def read_kind(data)
    kind = PrGraph::Shapes::EVENT_LOG
    map = data.fetch("rows").first.fetch("open_meta").fetch("giraffe_kind_map")
    current = map.fetch(kind)
    [kind, map, current]
  end

  private def read_legacy(map:, kind:, data:, current:)
    legacy = Giraffe::Backends::KindMap.previous_event_kind
    map[kind] = legacy
    old_shape = PrGraph::Shapes.build(activity: false).fetch(kind)
    data.fetch("shapes")[legacy] = data.fetch("shapes").delete(current).merge("kind" => legacy, "schema" => old_shape)
    [legacy, old_shape]
  end

  private def live_resource_write_fixture(data:, current:, legacy:, path:)
    data.fetch("artifacts").each { |record| record["kind"] = legacy if record["kind"] == current }
    File.write(path, JSON.generate(data))
  end

  private def assert_synced_for_temper_activity_round_trips(run)
    run = Giraffe::Run.load(run.path)
    run.update(status: "waiting_for_answers", questions: [{"id" => "q", "text" => "Which greeting?"}])
    run.answer("q", text: "Use fixed")
    assert run.sync["synced"]
    run
  end

  private def assert_shapes_for_temper_activity_round_trips(path:, old_shape:, legacy:)
    data = JSON.parse(File.read(path))
    assert_equal old_shape, data.dig("shapes", legacy, "schema"), "the pinned enforcing schema stays valid"
  end
end

class HarnessResourceCreateAcknowledgementTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_resource_create_lost_acknowledgement_is_reconciled_without_duplicate
    assert_cli(LostCreateAcknowledgement.new(PrGraph::TemperCli.new))
  end

  class LostCreateAcknowledgement
    def initialize(delegate)
      @delegate, @lost = delegate, false
    end

    def call(*args)
      result = delegate.call(*args)
      lose_acknowledgement if args.first(2) == ["resource", "create"] && !lost
      result
    end

    private

    attr_reader :delegate, :lost

    def lose_acknowledgement
      @lost = true
      raise PrGraph::TemperCli::Failed, "lost acknowledgement"
    end
  end

  private def assert_cli(cli)
    id, backend = read_id(cli)
    assert_open_meta_for_resource_create_lost_acknowledgement(backend: backend, id: id)
  end



  private def read_id(cli)
    id = SecureRandom.uuid
    backend = Giraffe::Backends::Temper.new(context: "+test/runs", run_id: id, ticket: ticket["id"], cli: cli,
                                            versioned: true, sleeper: ->(_delay) {})
    backend.define_singleton_method(:sleep) { |_delay| flunk "a real sleep ran despite the injected sleeper" }
    [id, backend]
  end

  private def assert_open_meta_for_resource_create_lost_acknowledgement(backend:, id:)
    backend.open!
    rows = JSON.parse(File.read(ENV["FAKE_TEMPER_CONTEXT"]))["rows"]
    assert_equal 1, rows.count { |row| row.dig("open_meta", "giraffe_run_id") == id }
  end
end
