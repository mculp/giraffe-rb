# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "tmpdir"
require "timeout"
require_relative "../lib/giraffe/controller"
require_relative "../lib/giraffe/graph_view"
require_relative "../lib/giraffe/observer"
require_relative "support/control_controller_fixture"

class ControllerLaunchTest < Minitest::Test
  include ControlControllerFixture

  def test_background_returns_before_the_first_model_call_and_retries_share_the_writer
    replies = launch_while_script_blocked
    path = assert_single_launch(replies)
    assert_writer_owns_run(path)
    assert_first_model_call(path: path, replies: replies)
    reject_changed_launch
  end

  private def launch_while_script_blocked
    File.delete(script)
    File.mkfifo(script, 0o600)
    # A foreground launcher would still be waiting on the script FIFO.
    replies = Timeout.timeout(12) { 2.times.map { Thread.new { cli(*start_args) } }.map(&:value) }
  end

  private def assert_single_launch(replies)
    assert_equal replies.first, replies.last
    assert_equal "accepted", replies.first["status"]
    path = replies.first["path"]
    assert_equal [path], Dir[File.join(root, "*", "run.jsonl")]
    path
  end

  private def assert_writer_owns_run(path)
    assert_raises(Giraffe::RunLocked) { Giraffe::Run.load(path).lock { flunk } }
    assert_match(/active harness/, rejected("resume", path, "--background"))
    Timeout.timeout(10) { File.write(script, JSON.generate(triage: [{questions: ["Where?"]}])) }
  end

  private def assert_first_model_call(path:, replies:)
    run = settled(path)
    assert_equal "Where?", run.state.dig("questions", 0, "text")
    assert_equal 1, run.state.dig("runtime", "script_positions", "triage")
    assert_equal replies.first, cli(*start_args)
  end

  private def reject_changed_launch
    File.write(ticket, JSON.generate(id: "DEMO-18", title: "Another", description: "Ticket"))
    assert_match(/different command/, rejected(*start_args))
  end
end

class ControllerRequestIdentityTest < Minitest::Test
  include ControlControllerFixture

  def test_answer_and_background_resume_use_revision_and_request_identity
    path, run, question, revision = pending_question
    answered = assert_answer_receipt(path: path, question: question, revision: revision)
    reject_stale_mutations(path: path, revision: revision, run: run, answered: answered)
    assert_resume_receipt(path: path, answered: answered)
  end

  private def pending_question
    path = cli(*start_args)["path"]
    run = settled(path)
    question = run.state.fetch("questions").first.fetch("id")
    revision = run.state.fetch("revision").to_s
    [path, run, question, revision]
  end

  private def assert_answer_receipt(path:, question:, revision:)
    assert_match(/stale revision/, rejected("answer", path, question, "Ada", "--expected-revision", "0"))
    args = ["answer", path, question, "Ada", "--expected-revision", revision, "--request-id", "reply"]
    answered = cli(*args)
    assert_answer_replay(answered: answered, args: args)
    answered
  end

  private def assert_answer_replay(answered:, args:)
    assert_equal answered, cli(*args)
    assert_match(/different command/, rejected(*args.map { |arg| arg == "Ada" ? "Bob" : arg }))
  end

  private def reject_stale_mutations(path:, revision:, run:, answered:)
    reject_stale_revisions(path: path, revision: revision)
    refute run.cancel_requested?
    assert_equal answered["graph"], cli("graph", path)
  end

  private def reject_stale_revisions(path:, revision:)
    %w[resume sync cancel].each do |command|
      assert_match(/stale revision/, rejected(command, path, "--expected-revision", revision))
    end
    assert_match(/stale revision/, rejected("resume", path, "--background", "--expected-revision", revision))
  end

  private def assert_resume_receipt(path:, answered:)
    args = ["resume", path, "--background", "--request-id", "continue", "--expected-revision", answered.dig("graph", "revision").to_s]
    handle = cli(*args)
    assert_equal "Which language?", settled(path).state.dig("questions", 0, "text")
    assert_equal handle, cli(*args)
    assert_equal 2, settled(path).state.dig("runtime", "script_positions", "triage")
  end

  def test_dry_run_and_invalid_requests_create_nothing
    assert_equal "dry_run", cli(*start_args, "--dry-run")["status"]
    assert_match(/invalid request/, rejected(*start_args[0...-1], "../other"))
    refute File.exist?(root)
  end

  def test_a_stale_background_resume_cannot_pause_a_queued_run
    run = Giraffe::Run.start(Giraffe::Config.load(config), ticket: JSON.parse(File.read(ticket)), deferred: true)
    assert_equal "queued", run.state["status"]
    assert_match(/stale revision/, rejected("resume", run.path, "--background", "--expected-revision", "0"))
    assert_equal run.state, Giraffe::Run.load(run.path).state
  end
end

class ControllerWriterHandshakeTest < Minitest::Test
  include ControlControllerFixture

  def test_a_delayed_writer_cannot_start_after_its_launch_was_paused
    controller = Giraffe::Controller.new(background: true, request_id: "late")
    expected = capture_timed_out_revision(controller)
    reject_late_writer(controller: controller, expected: expected)
  end

  private def capture_timed_out_revision(controller)
    expected = nil
    timeout = ->(_run, revision) { expected = revision; raise Giraffe::Error, "background startup timed out" }
    Giraffe::Background.stub(:handoff, timeout) { assert_delayed_launch_error(controller) }
    expected
  end

  private def assert_delayed_launch_error(controller)
    error = assert_raises(Giraffe::Error) { controller.start(Giraffe::Config.load(config), ticket: JSON.parse(File.read(ticket))) }
    assert_match(/background startup timed out/, error.message)
  end

  private def reject_late_writer(controller:, expected:)
    late = Giraffe::Run.load(controller.run.path)
    assert_equal "paused", late.state["status"]
    error = assert_raises(Giraffe::Error) { Giraffe::Harness.new(late).run(expected_revision: expected) }
    assert_match(/stale revision/, error.message)
    assert_equal %w[run_start pause], late.events.map { |event| event["e"] }
  end

  def test_the_writer_must_deliver_its_acknowledgement_before_starting
    run = create_deferred_run
    IO.pipe { |reader, writer| assert_closed_pipe_cannot_launch(run, reader: reader, writer: writer) }
    assert_equal ["run_start"], run.events.map { |event| event["e"] }
  end

  private def assert_closed_pipe_cannot_launch(run, reader:, writer:)
    reader.close
    Process.stub(:setsid, 1) do
      assert_raises(Giraffe::Error) { Giraffe::Background.new(writer).execute(run.path, expected_revision: run.state["revision"]) }
    end
  end

  private def create_deferred_run
    run = Giraffe::Run.start(Giraffe::Config.load(config), ticket: JSON.parse(File.read(ticket)), deferred: true)
  end
end

class ControllerMirrorCancellationTest < Minitest::Test
  include ControlControllerFixture

  def test_cancel_during_the_sync_after_a_question_is_settled_when_the_writer_exits
    database, run = start_for_sync
    cancel_during_sync(run)
    assert_cancelled_on_exit(run)
    assert_mirrored_cancellation(run: run, database: database)
  end

  private def cancel_during_sync(run)
    sync = run.method(:sync)
    run.define_singleton_method(:sync) do
      Giraffe::Run.load(path).cancel(expected_revision: state["revision"]) if state["status"] == "waiting_for_answers"
      sync.call
    end
  end

  private def assert_cancelled_on_exit(run)
    Giraffe::Harness.new(run).run
    assert run.cancel_requested?
    assert_equal "cancelled", Giraffe::Run.load(run.path).state["status"]
  end

  private def assert_mirrored_cancellation(run:, database:)
    restored = cli("restore", run.id, "--database", database, "--ticket", "DEMO-17", "--destination", File.join(dir, "cancelled"))
    assert_equal "cancelled", cli("status", restored["path"])["status"]
    assert_match(/cancelled/, rejected("answer", restored["path"], run.state["questions"].first["id"], "Hello"))
    assert_equal run.state["revision"], run.store.sync_status["revision"]
    assert_equal "cancelled", cli("resume", run.path)["status"]
  end

  def test_cancelling_an_idle_mirrored_run_updates_the_checkpoint
    database = File.join(dir, "runs.sqlite3")
    File.write(config, JSON.generate(settings.merge(store: "mirrored", backend: "sqlite", database: database)))
    run = settled(cli(*start_args)["path"])
    assert_equal "cancelled", cli("cancel", run.path)["status"]
    assert_restored_cancellation(run: run, database: database)
  end

  private def assert_restored_cancellation(run:, database:)
    restored = cli("restore", run.id, "--database", database, "--ticket", "DEMO-17", "--destination", File.join(dir, "restored"))
    assert_equal "cancelled", cli("status", restored["path"])["status"]
  end
end

class ControllerRestoreTest < Minitest::Test
  include ControlControllerFixture

  def test_direct_cli_mutations_against_a_restored_run_fail_without_creating_files
    database, run = sync_run_with_question
    restored_root, dest, restored = restore_for_inspection(run: run, database: database)
    before = tree_contents(dest)
    reject_restored_commands(restored.fetch("path"), question_id: run.state["questions"].first["id"])
    assert_unchanged_restore(run, root: restored_root, dest: dest, before: before)
  end

  private def assert_unchanged_restore(run, root:, dest:, before:)
    assert_equal before, tree_contents(dest), "rejected CLI mutations must create no lock, receipt, or cancellation marker"
    assert_restored_questions_are_unchanged(restored_root: root, run: run)
  end

  private def tree_contents(dest)
    Dir.glob(File.join(dest, "**", "*"), File::FNM_DOTMATCH)
      .reject { |path| %w[. ..].include?(File.basename(path)) }
      .sort.to_h { |path| [path, File.file?(path) ? File.binread(path) : :dir] }
  end

  private def reject_restored_commands(path, question_id:)
    [%W[cancel #{path}], ["answer", path, question_id, "Hello"], %W[resume #{path}], %W[sync #{path}]].each do |argv|
      assert_match(/read-only/, rejected(*argv))
    end
  end

  private def sync_run_with_question
    database, run = start_for_sync
    Giraffe::Harness.new(run).run
    assert_equal "waiting_for_answers", run.state["status"]
    assert run.sync["synced"]
    [database, run]
  end

  private def restore_for_inspection(run:, database:)
    restored_root = File.join(dir, "inspected-runs")
    dest = File.join(restored_root, run.id)
    restored = cli("restore", run.id, "--database", database, "--ticket", "DEMO-17", "--destination", dest)
    [restored_root, dest, restored]
  end

  private def assert_restored_questions_are_unchanged(restored_root:, run:)
    observed = Giraffe::Observer.new(restored_root).read(run.id).fetch("run")
    assert_equal false, observed["cancel_requested"]
    assert_equal 1, observed["questions"].length
  end
end

class ControllerRecoveryTest < Minitest::Test
  include ControlControllerFixture

  def test_unclaimed_job_is_paused_and_an_interrupted_request_cannot_create_another
    controller, config, ticket = interrupt_launch
    path = controller.run.path
    assert_recoverable_launch(path: path, controller: controller, config: config, ticket: ticket)
  end

  private def interrupt_launch
    controller = Giraffe::Controller.new(background: true, request_id: "lost")
    config = Giraffe::Config.load(self.config)
    ticket = JSON.parse(File.read(self.ticket))
    interrupt_writer_spawn(controller: controller, config: config, ticket: ticket)
    [controller, config, ticket]
  end

  private def interrupt_writer_spawn(controller:, config:, ticket:)
    Giraffe::Background.stub(:spawn_writer, ->(*) { raise Errno::EAGAIN }) do
      assert_raises(Errno::EAGAIN) { controller.start(config, ticket: ticket) }
    end
  end

  private def assert_recoverable_launch(path:, controller:, config:, ticket:)
    assert_equal "paused", Giraffe::Run.load(path).state["status"]
    error = assert_raises(Giraffe::Error) { controller.start(config, ticket: ticket) }
    assert_includes error.message, controller.run.id
    assert_equal [path], Dir[File.join(root, "*", "run.jsonl")]
    assert_equal "waiting_for_answers", cli("resume", path)["status"]
  end
end

class ControllerRunStatusTest < Minitest::Test
  include ControlControllerFixture

  def test_cancelled_questions_cannot_be_answered
    path = cli(*start_args)["path"]
    run = settled(path)
    question = cancel_waiting_run(run: run, path: path)
    assert_match(/cancelled/, rejected("answer", path, question, "Hello"))
    assert_equal "cancelled", cli("status", path)["status"]
  end

  private def cancel_waiting_run(run:, path:)
    question = run.state.fetch("questions").first.fetch("id")
    revision = run.state.fetch("revision").to_s
    assert_equal "cancelled", cli("cancel", path, "--expected-revision", revision)["status"]
    question
  end

  def test_queued_run_mirrors_its_first_records_and_can_be_restored
    database = File.join(dir, "runs.sqlite3")
    File.write(config, JSON.generate(settings.merge(store: "mirrored", backend: "sqlite", database: database)))
    run = settled(cli(*start_args)["path"])
    assert run.store.sync_status["synced"], run.store.sync_status.inspect
    assert_restored_run(run: run, database: database)
  end

  private def assert_restored_run(run:, database:)
    restored = cli("restore", run.id, "--database", database, "--ticket", "DEMO-17", "--destination", File.join(dir, "restored"))
    assert_equal run.events, Giraffe::Run.load(restored["path"]).events
    assert_equal run.state["questions"], cli("status", restored["path"])["questions"]
  end

  def test_detached_errors_are_visible_and_recoverable
    File.write(script, "{}")
    path = cli(*start_args)["path"]
    run = settled(path)
    assert_paused_with_model_error(run)
    resume_after_model_error(path)
  end

  private def assert_paused_with_model_error(run)
    assert_equal "paused", run.state["status"]
    assert_match(/no scripted step/, run.state["error"])
  end

  private def resume_after_model_error(path)
    File.write(script, JSON.generate(triage: [{questions: ["Where?"]}]))
    assert_equal "waiting_for_answers", cli("resume", path)["status"]
    assert_equal "cancelled", cli("cancel", path)["status"]
  end
end
