# frozen_string_literal: true

require_relative "support/harness_fixture"

class HarnessBackendSelectionTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_backends_build_temper_for_a_mirror_and_a_reader_from_a_configuration_that_names_it_or_none
    [:mirror, :reader].each do |role|
      backend_selection_assert_role(role: role)
    end
  end

  private def backend_selection_assert_role(role:)
    [{}, {"backend" => "temper"}].each { |settings| assert_temper_backend(role, settings: settings) }
    assert_role_for_assert_role(role)
  end

  private def assert_temper_backend(role, settings:)
    backend = Giraffe::Backends.public_send(role, settings.merge("context" => "+test/runs"), run_id: SecureRandom.uuid, ticket: ticket["id"])
    assert_instance_of Giraffe::Backends::Temper, backend
    assert_equal "+test/runs", backend.to_s
    refute backend.holds_run?
    assert_open_backend(backend)
  end

  private def assert_open_backend(backend)
    backend.open!
    assert backend.holds_run?
  end

  private def assert_role_for_assert_role(role)
    error = assert_raises(Giraffe::Error) { Giraffe::Backends.public_send(role, {"backend" => "postgres"}, run_id: SecureRandom.uuid, ticket: ticket["id"]) }
    assert_match(/unknown backend postgres/, error.message)
  end

  def test_backends_build_sqlite_for_a_mirror_and_a_reader_naming_the_database
    path, mirror, reader = backend_selection_read_path
    assert_mirror(mirror: mirror, reader: reader, path: path)
    backend_selection_assert_path(path: path, mirror: mirror, reader: reader)
  end

  private def backend_selection_read_path
    path = sqlite_path
    id = SecureRandom.uuid
    mirror = sqlite_mirror(path, id: id)
    reader = Giraffe::Backends.reader(sqlite_settings(path), run_id: id, ticket: ticket["id"])
    [path, mirror, reader]
  end

  private def assert_mirror(mirror:, reader:, path:)
    [mirror, reader].each do |backend|
      assert_instance_of Giraffe::Backends::Sqlite, backend
      assert_equal path, backend.to_s
    end
    refute mirror.holds_run?
  end

  private def backend_selection_assert_path(path:, mirror:, reader:)
    refute File.exist?(path), "asking whether a run exists must not create the database"
    mirror.open!
    assert mirror.holds_run?
    assert reader.holds_run?
  end
end

class HarnessSqliteRecordOrderTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_a_mirror_keeps_commits_in_commit_order_with_their_kind_precedence_and_correlation
    path, id, backend = read_path_for_mirror_keeps_commits_commit
    assert_backend(backend: backend, path: path, id: id)
  end

  private def assert_backend(backend:, path:, id:)
    kinds = [PrGraph::Shapes::EVENT_LOG, PrGraph::Shapes::MANIFEST, PrGraph::Shapes::EVENT_LOG, PrGraph::Shapes::ARTIFACT_LOG]
    committed = kinds.each_with_index.map do |kind, index|
      commit_fixture(index: index, backend: backend, kind: kind)
    end
    assert_committed(committed: committed, backend: backend, path: path, id: id)
  end

  private def commit_fixture(index:, backend:, kind:)
    content = {"transition_id" => "t#{index}", "events" => [{"seq" => 9 - index}]}
    backend.commit(kind: kind, content: content, precedence: 9 - index, correlation: "c#{index}")
    [kind, 9 - index, "c#{index}", content]
  end

  private def read_path_for_mirror_keeps_commits_commit
    path = sqlite_path
    id = SecureRandom.uuid
    backend = sqlite_mirror(path, id: id).open!
    [path, id, backend]
  end

  private def assert_committed(committed:, backend:, path:, id:)
    assert_equal committed.select { |row| row[0] == PrGraph::Shapes::EVENT_LOG }.map(&:last), backend.contents(PrGraph::Shapes::EVENT_LOG)
    stored = sqlite_select(path, sql: "SELECT kind, precedence, correlation, content FROM records WHERE run_id = ? ORDER BY id", binds: [id])
    assert_equal committed.map { |kind, precedence, correlation, _| [kind, precedence, correlation] }, stored.map { |row| row.first(3) }
    assert_equal committed.map(&:last), stored.map { |row| JSON.parse(row.last) }
  end

  def test_two_runs_in_one_database_each_see_only_their_own_records
    first, second = read_first
    sqlite_record_order_assert_first(first: first, second: second)
  end

  private def read_first
    path = sqlite_path
    first, second = Array.new(2) { sqlite_mirror(path, id: SecureRandom.uuid).open! }
    first.commit(kind: PrGraph::Shapes::MANIFEST, content: {"name" => "a", "text" => "one"}, precedence: 0, correlation: "x")
    second.commit(kind: PrGraph::Shapes::MANIFEST, content: {"name" => "b", "text" => "two"}, precedence: 0, correlation: "y")
    [first, second]
  end

  private def sqlite_record_order_assert_first(first:, second:)
    assert_equal [{"name" => "a", "text" => "one"}], first.contents(PrGraph::Shapes::MANIFEST)
    assert_equal [{"name" => "b", "text" => "two"}], second.contents(PrGraph::Shapes::MANIFEST)
  end

  def test_opening_a_run_twice_leaves_one_row_for_it
    path = sqlite_path
    id = SecureRandom.uuid
    2.times { sqlite_mirror(path, id: id).open! }
    sqlite_mirror(path, id: id).open!.open!
    assert_equal [[id]], sqlite_select(path, sql: "SELECT run_id FROM runs")
  end

  # Every append reads a kind's records for its run back, and one file holds many runs, so that read has to come from the
  # index, already in commit order, instead of scanning every run's records. A file made before the index existed gets it
  # the next time a mirror opens it.
  def test_a_kinds_records_are_read_through_an_index_and_a_file_without_one_gains_it_on_the_next_open
    path, id = read_path_for_kinds_records_are_read
    sqlite_record_order_assert_path(path: path, id: id)
  end

  private def sqlite_record_order_assert_path(path:, id:)
    plan = lambda do
      sql = "EXPLAIN QUERY PLAN SELECT content FROM records WHERE run_id = ? AND kind = ? ORDER BY id"
      sqlite_select(path, sql: sql, binds: [id, PrGraph::Shapes::EVENT_LOG]).map(&:last).join("; ")
    end
    assert_path_for_kinds_records_are_read_3(path: path, id: id, plan: plan)
  end

  private def assert_path_for_kinds_records_are_read_3(path:, id:, plan:)
    assert_path_for_kinds_records_are_read(path: path, id: id, plan: plan)
    assert_path_for_kinds_records_are_read_2(path: path, id: id, plan: plan)
  end

  private def read_path_for_kinds_records_are_read
    path = sqlite_path
    id = SecureRandom.uuid
    [path, id]
  end

  private def assert_path_for_kinds_records_are_read(path:, id:, plan:)
    sqlite_mirror(path, id: id).open!
    assert_match(/USING INDEX records_by_run_kind/, plan.call)
    refute_match(/TEMP B-TREE/, plan.call, "the index also returns the records in the order they were committed")
    sqlite_exec(path, sql: "DROP INDEX records_by_run_kind")
    refute_match(/INDEX/, plan.call)
  end

  private def assert_path_for_kinds_records_are_read_2(path:, id:, plan:)
    sqlite_mirror(path, id: id).open!
    assert_match(/USING INDEX records_by_run_kind/, plan.call)
  end

  def test_the_same_record_committed_twice_is_appended_twice_and_read_once
    path, id, backend = read_path_for_same_record_committed_twice
    sqlite_record_order_assert_events(backend: backend, id: id, path: path)
  end

  private def read_path_for_same_record_committed_twice
    path, id = sqlite_path, SecureRandom.uuid
    backend = sqlite_mirror(path, id: id)
    [path, id, backend]
  end

  private def sqlite_record_order_assert_events(backend:, id:, path:)
    store = PrGraph::Store.new(backend: backend, run_id: id).open!
    content = {"transition_id" => SecureRandom.uuid, "events" => [{"seq" => 1, "e" => "node"}]}
    2.times { store.commit(kind: PrGraph::Store::EVENT_LOG, content: content, precedence: 1, correlation: id) }
    assert_equal 2, sqlite_select(path, sql: "SELECT count(*) FROM records WHERE run_id = ?", binds: [id]).dig(0, 0)
    assert_equal content["events"], PrGraph::HydrationRecords.new(PrGraph::StoreRecords.new(backend: backend, run_id: id), basename: "run").read.journals.fetch(".jsonl")
  end
end

class HarnessSqliteRunHistoryTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_a_mirrored_run_on_sqlite_writes_as_it_goes_syncs_and_never_changes_a_row_it_wrote
    path, run, before = assert_path_for_mirrored_run_on_sqlite
    after = sqlite_run_history_assert_synced(run: run, path: path)
    sqlite_run_history_assert_after(after: after, before: before, path: path)
  end

  private def assert_path_for_mirrored_run_on_sqlite
    path = sqlite_path
    run = start(store: "mirrored", backend: "sqlite", database: path)
    before = {records: sqlite_select(path, sql: "SELECT * FROM records ORDER BY id"), runs: sqlite_select(path, sql: "SELECT * FROM runs")}
    refute_empty before[:records]
    [path, run, before]
  end

  private def sqlite_run_history_assert_synced(run:, path:)
    assert run.sync["synced"]
    execute(run)
    sqlite_mirror(path, id: run.id).open!
    assert Giraffe::Run.load(run.path).sync["synced"]
    after = sqlite_select(path, sql: "SELECT * FROM records ORDER BY id")
  end

  private def sqlite_run_history_assert_after(after:, before:, path:)
    assert_operator after.length, :>, before[:records].length
    assert_equal before[:records], after.first(before[:records].length)
    assert_equal before[:runs], sqlite_select(path, sql: "SELECT * FROM runs")
  end

  def test_a_stored_kind_map_that_differs_from_this_release_is_refused_for_a_mirror_and_a_reader
    path, id = read_path_for_stored_kind_map_differs
    [-> { sqlite_mirror(path, id: id).open! }, -> { Giraffe::Backends.reader(sqlite_settings(path), run_id: id, ticket: ticket["id"]).holds_run? }].each do |attempt|
      error = assert_raises(PrGraph::Store::Error) { attempt.call }
      assert_match(/run uses different contracts; resume it with its pinned Giraffe release/, error.message)
    end
  end

  private def read_path_for_stored_kind_map_differs
    path = sqlite_path
    id = SecureRandom.uuid
    sqlite_mirror(path, id: id).open!
    sqlite_exec(path, sql: "UPDATE runs SET kind_map = ? WHERE run_id = ?", binds: [JSON.generate("giraffe-run-event-log" => "giraffe-run-event-log-0000000000000000"), id])
    [path, id]
  end

  def test_sqlite_mirror_accepts_the_pre_activity_schema_pin
    path, run = read_path_for_sqlite_mirror_accepts_pre
    assert_synced_for_sqlite_mirror_accepts_pre(run: run, path: path)
  end

  private def read_path_for_sqlite_mirror_accepts_pre
    path = sqlite_path
    run = start(store: "mirrored", backend: "sqlite", database: path)
    previous = Giraffe::Backends::KindMap.current(PrGraph::Shapes.build(activity: false))
    sqlite_exec(path, sql: "UPDATE runs SET kind_map = ? WHERE run_id = ?", binds: [JSON.generate(previous), run.id])
    [path, run]
  end

  private def assert_synced_for_sqlite_mirror_accepts_pre(run:, path:)
    run = Giraffe::Run.load(run.path)
    run.update(status: "waiting_for_answers", questions: [{"id" => "q", "text" => "Which greeting?"}])
    assert run.sync["synced"]
    assert_equal %w[run_start question pause], sqlite_events(path, id: run.id).map { |event| event.fetch("e") }
  end

  def test_a_reader_on_a_missing_database_names_the_path_and_creates_nothing
    path = sqlite_path
    reader = Giraffe::Backends.reader(sqlite_settings(path), run_id: SecureRandom.uuid, ticket: ticket["id"])
    error = assert_raises(PrGraph::Store::Error) { reader.holds_run? }
    assert_includes error.message, path
    refute File.exist?(path)
  end
end

class HarnessSqliteMissingRunTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_restore_from_a_missing_database_names_the_path_and_creates_neither_it_nor_the_destination
    path, destination, result = read_path_for_restore_from_missing_database
    sqlite_missing_run_assert_error(result: result, path: path, destination: destination)
  end

  private def read_path_for_restore_from_missing_database
    path = sqlite_path
    destination = File.join(tmp, "restored")
    result = command.capture([RbConfig.ruby, File.join(ROOT, "bin/giraffe"), "restore", SecureRandom.uuid, "--database", path,
                               "--ticket", ticket["id"], "--destination", destination], cwd: tmp)
    [path, destination, result]
  end

  private def sqlite_missing_run_assert_error(result:, path:, destination:)
    refute_equal 0, result["status"]
    assert_includes JSON.parse(result["stderr"]).fetch("error"), path
    refute File.exist?(path)
    refute File.exist?(destination)
  end

  def test_a_database_without_the_run_holds_no_run_for_it
    path, id, reader = read_path_for_database_without_run_holds
    assert_reader(reader: reader, id: id, path: path)
  end

  private def read_path_for_database_without_run_holds
    path = sqlite_path
    sqlite_mirror(path, id: SecureRandom.uuid).open!
    id = SecureRandom.uuid
    reader = Giraffe::Backends.reader(sqlite_settings(path), run_id: id, ticket: ticket["id"])
    [path, id, reader]
  end

  private def assert_reader(reader:, id:, path:)
    refute reader.holds_run?
    error = assert_raises(PrGraph::Store::Error) { PrGraph::Store.new(backend: reader, run_id: id).latest_checkpoint }
    assert_equal "#{path} holds no run #{id}", error.message
  end
end

class HarnessSqliteProcessContentionTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_two_processes_committing_to_one_database_both_succeed_without_a_lock_error
    path, ids = read_path_for_two_processes_committing_one
    pids = ids.each_with_index.map do |id, n|
      sqlite_process_contention_prepare_path(path: path, id: id, n: n)
    end
    prepare_pids(pids: pids, ids: ids, path: path)
  end

  private def sqlite_process_contention_prepare_path(path:, id:, n:)
    fork { commit_in_child(path, id: id, worker: n) }
  end

  private def commit_in_child(path, id:, worker:)
    backend = sqlite_mirror(path, id: id).open!
    200.times { |i| backend.commit(kind: PrGraph::Shapes::MANIFEST, content: {"name" => "n#{i}", "text" => "p#{worker}"}, precedence: i, correlation: id) }
    exit!(0)
  rescue StandardError => error
    fail_child(error, worker: worker)
  end

  private def fail_child(error, worker:)
    File.write(File.join(tmp, "child-#{worker}.err"), error.message)
    exit!(1)
  end

  private def read_path_for_two_processes_committing_one
    require "sqlite3"
    path = sqlite_path
    ids = Array.new(2) { SecureRandom.uuid }
    [path, ids]
  end

  private def prepare_pids(pids:, ids:, path:)
    pids.each { |pid| assert Process.wait2(pid).last.success?, Dir[File.join(tmp, "child-*.err")].map { |file| File.read(file) }.join("; ") }
    ids.each do |id|
      names = sqlite_select(path, sql: "SELECT content FROM records WHERE run_id = ? ORDER BY id", binds: [id]).map { |row| JSON.parse(row.first)["name"] }
      assert_equal Array.new(200) { |i| "n#{i}" }, names
    end
  end

  def test_choosing_sqlite_without_the_gem_fails_naming_the_install_and_prints_no_backtrace
    shim, ticket_file = read_shim
    result = sqlite_process_contention_write_fixture(ticket_file: ticket_file, shim: shim)
    assert_error_for_choosing_sqlite_without_gem(result)
  end

  private def read_shim
    shim = File.join(tmp, "shim")
    FileUtils.mkdir_p(shim)
    File.write(File.join(shim, "sqlite3.rb"), "raise LoadError, 'cannot load such file -- sqlite3'\n")
    ticket_file = File.join(tmp, "ticket.json")
    [shim, ticket_file]
  end

  private def sqlite_process_contention_write_fixture(ticket_file:, shim:)
    config_file = File.join(tmp, "giraffe.json")
    File.write(ticket_file, JSON.generate(ticket))
    File.write(config_file, JSON.generate(config(store: "mirrored", backend: "sqlite", database: sqlite_path).data))
    result = command.capture([RbConfig.ruby, "-I", shim, File.join(ROOT, "bin/giraffe"), "start", "--ticket-file", ticket_file, "--config", config_file], cwd: tmp)
  end

  private def assert_error_for_choosing_sqlite_without_gem(result)
    refute_equal 0, result["status"]
    assert_includes JSON.parse(result["stderr"]).fetch("error"), "gem install sqlite3"
    refute_match(/\.rb:\d+/, result["stderr"])
  end
end

class HarnessBackendLoadingTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_a_temper_run_never_loads_the_sqlite_gem
    config_file, ticket_file = read_config_file
    assert_config_file(config_file: config_file, ticket_file: ticket_file)
  end

  private def read_config_file
    config_file = File.join(tmp, "giraffe.json")
    ticket_file = File.join(tmp, "ticket.json")
    File.write(config_file, JSON.generate(config(store: "mirrored").data))
    File.write(ticket_file, JSON.generate(ticket))
    [config_file, ticket_file]
  end

  private def assert_config_file(config_file:, ticket_file:)
    code = 'require "json"; require ARGV[0]; run = Giraffe::Run.start(Giraffe::Config.load(ARGV[1]), ticket: JSON.parse(File.read(ARGV[2]))); ' \
           'run.sync; puts $LOADED_FEATURES.grep(/sqlite3/).inspect'
    output = command.run!([RbConfig.ruby, "-e", code, File.join(ROOT, "lib/giraffe/harness"), config_file, ticket_file], cwd: tmp)
    assert_equal "[]", output.lines.last.strip
  end
end

class HarnessSqliteSyncTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_sqlite_outage_then_sync_adds_only_the_missing_rows_and_repeats_add_none
    path, run, before = read_path_for_sqlite_outage_then_sync
    loaded = Giraffe::Run.load(run.path)
    assert_path_for_sqlite_outage_then_sync(path: path, loaded: loaded, before: before)
    synced = assert_synced_for_sqlite_outage_then_sync(loaded: loaded, path: path, before: before, run: run)
    assert_loaded(loaded: loaded, synced: synced, path: path)
  end

  private def read_path_for_sqlite_outage_then_sync
    path = sqlite_path
    run = start(store: "mirrored", backend: "sqlite", database: path)
    before = sqlite_select(path, sql: "SELECT * FROM records ORDER BY id")
    [path, run, before]
  end

  private def assert_path_for_sqlite_outage_then_sync(path:, loaded:, before:)
    during_sqlite_outage(path) do
      loaded.coordinator.start("TRIAGE")
      refute loaded.sync["synced"]
    end
    assert_equal before, sqlite_select(path, sql: "SELECT * FROM records ORDER BY id"), "nothing reaches the database during the outage"
  end

  private def assert_synced_for_sqlite_outage_then_sync(loaded:, path:, before:, run:)
    assert loaded.sync["synced"]
    synced = sqlite_select(path, sql: "SELECT * FROM records ORDER BY id")
    assert_equal before, synced.first(before.length)
    assert_equal loaded.events.length, sqlite_events(path, id: run.id).length
    synced
  end

  private def assert_loaded(loaded:, synced:, path:)
    2.times { assert loaded.sync["synced"] }
    assert_equal synced, sqlite_select(path, sql: "SELECT * FROM records ORDER BY id")
  end

  def test_sqlite_sync_reports_a_diverged_history_naming_the_database_not_temper
    path, run, stray = assert_synced_for_sqlite_sync_reports_diverged
    status = assert_synced_for_sqlite_sync_reports_diverged_2(path: path, run: run, stray: stray)
    assert_error_for_sqlite_sync_reports_diverged(status: status, path: path)
  end

  private def assert_synced_for_sqlite_sync_reports_diverged
    path = sqlite_path
    run = start(store: "mirrored", backend: "sqlite", database: path)
    assert run.sync["synced"]
    stray = {"transition_id" => SecureRandom.uuid, "events" => [{"seq" => 99, "e" => "stray"}]}
    [path, run, stray]
  end

  private def assert_synced_for_sqlite_sync_reports_diverged_2(path:, run:, stray:)
    sqlite_exec(path, sql: "INSERT INTO records (run_id, kind, content, precedence, correlation) VALUES (?, ?, ?, ?, ?)",
                binds: [run.id, PrGraph::Shapes::EVENT_LOG, JSON.generate(stray), 99, run.id])
    status = run.sync
    refute status["synced"]
    status
  end

  private def assert_error_for_sqlite_sync_reports_diverged(status:, path:)
    assert_includes status["error"], "#{path} history diverges"
    refute_includes status["error"], "Temper"
  end
end

class HarnessSqliteRestoreTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_cli_restore_from_sqlite_rebuilds_a_run_that_validates_with_events_in_recorded_order
    path, run = assert_synced_for_cli_restore_from_sqlite
    sequence = sqlite_restore_assert_graph(run: run, path: path)
    sqlite_restore_assert_seq(run: run, sequence: sequence, path: path)
  end

  private def assert_synced_for_cli_restore_from_sqlite
    path = sqlite_path
    run = start(store: "mirrored", backend: "sqlite", database: path)
    execute(run)
    assert run.sync["synced"]
    [path, run]
  end

  private def sqlite_restore_assert_graph(run:, path:)
    restored = cli("restore", run.id, "--database", path, "--ticket", ticket["id"], "--destination", File.join(tmp, "restored"))
    assert_equal "restored", restored["status"]
    assert_equal run.id, cli("status", restored["path"]).dig("graph", "run_id")
    sequence = Giraffe::Run.load(restored["path"]).events.map { |event| event["seq"] }
  end

  private def sqlite_restore_assert_seq(run:, sequence:, path:)
    assert_equal run.events.map { |event| event["seq"] }, sequence
    assert_equal sequence.sort.uniq, sequence
    assert_equal sequence, sqlite_events(path, id: run.id).map { |event| event["seq"] }
  end

  def test_cli_restore_refuses_a_sqlite_history_whose_stored_record_was_tampered_with
    path, run = assert_synced_for_cli_restore_refuses_sqlite
    destination = sqlite_restore_read_destination(path: path, run: run)
    assert_path_for_cli_restore_refuses_sqlite(run: run, path: path, destination: destination)
  end

  private def assert_synced_for_cli_restore_refuses_sqlite
    path = sqlite_path
    run = start(store: "mirrored", backend: "sqlite", database: path)
    execute(run)
    assert run.sync["synced"]
    [path, run]
  end

  private def sqlite_restore_read_destination(path:, run:)
    id, text = sqlite_select(path, sql: "SELECT id, content FROM records WHERE run_id = ? AND kind = ? ORDER BY id LIMIT 1", binds: [run.id, PrGraph::Shapes::EVENT_LOG]).first
    content = JSON.parse(text)
    content["events"][0]["seq"] += 100
    sqlite_exec(path, sql: "UPDATE records SET content = ? WHERE id = ?", binds: [JSON.generate(content), id])
    destination = File.join(tmp, "restored")
  end

  private def assert_path_for_cli_restore_refuses_sqlite(run:, path:, destination:)
    refute_empty cli_failure("restore", run.id, "--database", path, "--ticket", ticket["id"], "--destination", destination)
    refute File.exist?(File.join(destination, "run.jsonl"))
  end

  def test_cli_restore_refuses_a_database_other_than_the_one_the_run_froze
    path, run, copy = assert_synced_for_cli_restore_refuses_database
    assert_path_for_cli_restore_refuses_database(path: path, copy: copy, run: run)
  end

  private def assert_synced_for_cli_restore_refuses_database
    path = sqlite_path
    run = start(store: "mirrored", backend: "sqlite", database: path)
    assert run.sync["synced"]
    copy = File.join(tmp, "copy.sqlite3")
    [path, run, copy]
  end

  private def assert_path_for_cli_restore_refuses_database(path:, copy:, run:)
    FileUtils.cp(path, copy)
    message = cli_failure("restore", run.id, "--database", copy, "--ticket", ticket["id"], "--destination", File.join(tmp, "restored"))
    assert_includes message, "checkpoint identity mismatch"
  end

  def test_cli_restore_from_sqlite_refuses_a_checkpoint_frozen_on_temper
    path, run = assert_synced_with_mirrored
    message = read_message(path: path, run: run)
    assert_includes message, "checkpoint identity mismatch"
  end

  private def assert_synced_with_mirrored
    path = sqlite_path
    run = start(store: "mirrored", backend: "sqlite", database: path)
    assert run.sync["synced"]
    [path, run]
  end

  private def read_message(path:, run:)
    id, text = sqlite_select(path, sql: "SELECT id, content FROM records WHERE run_id = ? AND kind = ? ORDER BY id DESC LIMIT 1", binds: [run.id, PrGraph::Shapes::HARNESS]).first
    state = JSON.parse(text)
    state["config"] = state["config"].except("backend", "database").merge("context" => "+test/runs")
    sqlite_exec(path, sql: "UPDATE records SET content = ? WHERE id = ?", binds: [JSON.generate(state), id])
    message = cli_failure("restore", run.id, "--database", path, "--ticket", ticket["id"], "--destination", File.join(tmp, "restored"))
  end
end

class HarnessRestoreOptionsTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_cli_restore_takes_exactly_one_of_context_and_database
    common, both = assert_synced_for_cli_restore_takes_exactly
    assert_both(both: both, common: common)
    refute File.exist?(sqlite_path)
  end

  private def assert_synced_for_cli_restore_takes_exactly
    run = start(store: "mirrored")
    assert run.sync["synced"]
    common = [run.id, "--ticket", ticket["id"], "--destination", File.join(tmp, "restored")]
    both = cli_failure("restore", *common, "--context", "+test/runs", "--database", sqlite_path)
    [common, both]
  end

  private def assert_both(both:, common:)
    assert_match(/not both/, both)
    neither = cli_failure("restore", *common)
    assert_includes neither, "--context"
    assert_includes neither, "--database"
    refute File.exist?(File.join(tmp, "restored"))
  end

  # A restore says where to read from with exactly one of its two flags, and the refusal says which flags it takes.
  def test_a_home_is_named_by_exactly_one_of_a_context_and_a_database
    assert_home_named_by
    [{}, {context: nil, database: nil}].each do |nothing|
      neither = assert_raises(Giraffe::Error) { Giraffe::Backends::Home.from(**nothing) }
      assert_equal "restore needs --context REF or --database PATH", neither.message
    end
  end

  private def assert_home_named_by
    both = assert_raises(Giraffe::Error) { Giraffe::Backends::Home.from(context: "+test/runs", database: sqlite_path) }
    assert_equal "restore takes either --context REF or --database PATH, not both", both.message
  end

  # The settings a home answers are what Backends.reader builds a backend from: a Temper context as given, and a SQLite
  # database as an absolute path, which is the form a run freezes it in.
  def test_a_home_answers_the_settings_its_backend_reader_is_built_from
    context, waits = assert_context
    temper = assert_temper(context: context, waits: waits)
    database = assert_database(temper: temper, waits: waits)
    sqlite = assert_database_for_home_answers_settings_backend(database)
    assert_database_for_home_answers_settings_backend_2(sqlite: sqlite, database: database)
  end

  private def assert_context
    context = Giraffe::Backends::Home.from(context: "+test/runs").settings
    assert_equal({"backend" => "temper", "context" => "+test/runs"}, context)
    waits = []
    [context, waits]
  end

  private def assert_temper(context:, waits:)
    temper = Giraffe::Backends.reader(context, run_id: SecureRandom.uuid, ticket: ticket["id"],
                                               sleeper: ->(delay) { waits << delay })
    assert_instance_of Giraffe::Backends::Temper, temper
    assert_equal "+test/runs", temper.to_s
    temper
  end

  private def assert_database(temper:, waits:)
    ENV["FAKE_TEMPER_FAIL"] = "resource list"
    assert_raises(PrGraph::Store::Error) { temper.holds_run? }
    assert_equal [1, 5, 25], waits
    ENV.delete("FAKE_TEMPER_FAIL")
    database = Giraffe::Backends::Home.from(database: "data/runs.sqlite3").settings
  end

  private def assert_database_for_home_answers_settings_backend(database)
    assert_equal %w[backend database], database.keys
    assert_equal "sqlite", database["backend"]
    assert File.absolute_path?(database["database"]), "#{database['database']} is not absolute"
    assert database["database"].end_with?("/data/runs.sqlite3")
    sqlite = Giraffe::Backends.reader(database, run_id: SecureRandom.uuid, ticket: ticket["id"])
  end

  private def assert_database_for_home_answers_settings_backend_2(sqlite:, database:)
    assert_instance_of Giraffe::Backends::Sqlite, sqlite
    assert_equal database["database"], sqlite.to_s
  end
end

class HarnessFrozenStorageTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  # A checkpoint belongs to the backend and context its configuration froze at start. A configuration from before `backend`
  # existed, or one that leaves it nil, froze Temper, and no configuration at all names no home.
  def test_a_temper_home_is_named_only_by_a_configuration_frozen_on_temper_with_the_same_context
    home = frozen_storage_read_home
    [{"backend" => "temper", "context" => "+other/runs"}, {"backend" => "temper"}, {"backend" => "sqlite", "context" => "+test/runs"},
     {"backend" => "sqlite", "database" => sqlite_path}, {}, nil].each do |frozen|
      refute home.named_by?(frozen), "#{frozen.inspect} should not name the home"
    end
  end

  private def frozen_storage_read_home
    home = Giraffe::Backends::Home.from(context: "+test/runs")
    [{"backend" => "temper", "context" => "+test/runs"}, {"context" => "+test/runs"}, {"backend" => nil, "context" => "+test/runs"}].each do |frozen|
      assert home.named_by?(frozen), "#{frozen.inspect} should name the home"
    end
    home
  end

  # A SQLite home is named only by a configuration frozen on SQLite with the same database file. One from before `backend`
  # existed froze Temper, so it never names a SQLite home, whatever else it holds.
  def test_a_sqlite_home_is_named_only_by_a_configuration_frozen_on_sqlite_with_the_same_database
    home = frozen_storage_assert_home
    [{"backend" => "sqlite", "database" => File.join(tmp, "other.sqlite3")}, {"backend" => "sqlite"}, {"backend" => "temper", "database" => sqlite_path},
     {"database" => sqlite_path}, {"context" => "+test/runs"}, {}, nil].each do |frozen|
      refute home.named_by?(frozen), "#{frozen.inspect} should not name the home"
    end
  end

  private def frozen_storage_assert_home
    home = Giraffe::Backends::Home.from(database: sqlite_path)
    assert home.named_by?({"backend" => "sqlite", "database" => sqlite_path})
    home
  end

  def test_runs_frozen_on_temper_keep_syncing_to_temper_after_giraffe_json_is_edited_to_sqlite
    path, temper, older = assert_path_for_runs_frozen_on_temper
    [temper, older].each do |started|
      assert_synced(started)
    end
    assert_temper_for_runs_frozen_on_temper(temper: temper, older: older, path: path)
  end

  private def assert_synced(started)
    loaded = Giraffe::Run.load(started.path)
    loaded.coordinator.start("TRIAGE")
    assert loaded.sync["synced"]
  end

  private def assert_path_for_runs_frozen_on_temper
    path, temper, older = frozen_storage_assert_config
    write_fixture_for_runs_frozen_on_temper(path)
    [path, temper, older]
  end

  private def frozen_storage_assert_config
    path = sqlite_path
    temper = start(store: "mirrored")
    older = Giraffe::Run.start(Giraffe::Config.new(config(store: "mirrored").data.except("backend")), ticket: ticket.merge("id" => "DEMO-2"))
    refute older.state["config"].key?("backend")
    [path, temper, older]
  end

  private def write_fixture_for_runs_frozen_on_temper(path)
    edited = File.join(tmp, "giraffe.json")
    File.write(edited, JSON.generate(config(store: "mirrored", backend: "sqlite", database: path).data))
  end

  private def assert_temper_for_runs_frozen_on_temper(temper:, older:, path:)
    held = JSON.parse(File.read(ENV["FAKE_TEMPER_CONTEXT"]))["rows"].map { |row| row.dig("open_meta", "giraffe_run_id") }
    assert_equal [temper.id, older.id].sort, held.sort
    refute File.exist?(path), "a run started on Temper writes nothing to a SQLite file"
  end
end

class HarnessBackendConfigTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_backend_defaults_to_temper_and_nothing_else_is_accepted
    assert_equal "temper", config["backend"]
    assert_equal "sqlite", config(backend: "sqlite")["backend"]
    assert_match(/postgres/, assert_raises(Giraffe::Error) { config(backend: "postgres") }.message)
    assert_match(/backend must be temper or sqlite/, assert_raises(Giraffe::Error) { config(backend: nil) }.message)
  end

  def test_sqlite_database_defaults_into_runs_dir_and_a_relative_one_resolves_against_the_config_file
    folder, file = assert_database_for_sqlite_database_defaults_into
    assert_database_with_sqlite(file: file, folder: folder)
  end

  private def assert_database_for_sqlite_database_defaults_into
    assert_equal File.join(tmp, "runs", "giraffe.sqlite3"), config(backend: "sqlite")["database"]
    folder = File.join(tmp, "conf")
    FileUtils.mkdir_p(folder)
    file = File.join(folder, "giraffe.json")
    [folder, file]
  end

  private def assert_database_with_sqlite(file:, folder:)
    raw = config(backend: "sqlite", store: "mirrored").data.except("repo", "runs_dir", "profiles", "database")
    File.write(file, JSON.generate(raw.merge("repo" => repo, "database" => "data/mine.sqlite3")))
    assert_equal File.join(folder, "data", "mine.sqlite3"), Giraffe::Config.load(file)["database"]
  end

  def test_each_backend_refuses_the_key_it_does_not_read_and_sqlite_mirrored_needs_no_context
    assert_match(/database.*temper/, assert_raises(Giraffe::Error) { config(database: "x.sqlite3") }.message)
    assert_match(/database.*temper/, assert_raises(Giraffe::Error) { config(backend: "temper", database: "x.sqlite3") }.message)
    assert_match(/context.*sqlite/, assert_raises(Giraffe::Error) { config(backend: "sqlite", context: "+test/runs") }.message)
    assert_equal "mirrored", config(backend: "sqlite", store: "mirrored")["store"]
  end

  def test_configs_without_a_backend_or_naming_temper_are_accepted_as_before
    assert_match(/context is required/, assert_raises(Giraffe::Error) { config(store: "mirrored", context: nil) }.message)
    [{}, {"backend" => "temper"}].each do |named|
      assert_store(named)
    end
  end

  private def assert_store(named)
    data = config.data.except("backend").merge(named)
    assert_equal "local", Giraffe::Config.new(data)["store"], "a context with the local store is accepted"
    assert_equal "mirrored", Giraffe::Config.new(data.merge("store" => "mirrored"))["store"]
  end

  def test_run_started_without_a_backend_still_loads_and_mirrors_to_temper
    run = assert_synced_for_run_started_without_backend
    assert_run_started_without(run)
  end

  private def assert_synced_for_run_started_without_backend
    older = Giraffe::Config.new(config(store: "mirrored").data.except("backend"))
    run = Giraffe::Run.start(older, ticket: ticket)
    refute run.state["config"].key?("backend")
    assert Giraffe::Run.load(run.path).sync["synced"]
    run
  end

  private def assert_run_started_without(run)
    held = JSON.parse(File.read(ENV["FAKE_TEMPER_CONTEXT"]))["rows"].map { |row| row.dig("open_meta", "giraffe_run_id") }
    assert_equal [run.id], held
  end
end
