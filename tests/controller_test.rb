# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "tmpdir"
require "timeout"
require_relative "../lib/giraffe/controller"
require_relative "../lib/giraffe/graph_view"
require_relative "../lib/giraffe/observer"

class ControllerTest < Minitest::Test
  CLI = File.expand_path("../bin/giraffe", __dir__)

  def setup
    @dir = Dir.mktmpdir("giraffe controller ")
    @repo = File.join(@dir, "app")
    @root = File.join(@dir, "runs")
    @script = File.join(@dir, "script.json")
    @config = File.join(@dir, "config.json")
    @ticket = File.join(@dir, "ticket.json")
    Dir.mkdir(@repo)
    git("init", "-b", "main")
    git("-c", "user.name=Test", "-c", "user.email=test@example.org", "-c", "core.hooksPath=/dev/null",
        "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "base")
    git("remote", "add", "origin", File.join(@dir, "offline.git"))
    File.write(@ticket, JSON.generate(id: "DEMO-17", title: "Change the greeting", description: "Private ticket body"))
    File.write(@script, JSON.generate(triage: [{questions: ["Who is the audience?"]}, {questions: ["Which language?"]}]))
    @settings = {repo: @repo, runs_dir: @root, base: "main", store: "local", github_repo: "example/app",
                 runner: "scripted", script: @script, checks: [["true"]], spec_command: ["ruby", "{spec}"]}
    File.write(@config, JSON.generate(@settings))
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def git(*args)
    text, status = Open3.capture2e("git", *args, chdir: @repo)
    raise text unless status.success?
  end

  def raw(*args)
    Open3.capture3(RbConfig.ruby, CLI, *args, chdir: @dir)
  end

  def cli(*args)
    out, err, status = raw(*args)
    assert status.success?, err
    JSON.parse(out)
  end

  def rejected(*args)
    out, err, status = raw(*args)
    refute status.success?, out
    JSON.parse(err).fetch("error")
  end

  def start_args
    ["start", "--config", @config, "--ticket-file", @ticket, "--background", "--request-id", "demo-start"]
  end

  # Wait for the writer to release its lease as well as for the final journal append.
  def settled(path)
    Timeout.timeout(15) do
      loop do
        run = Giraffe::Run.load(path)
        run.lock { return run unless %w[queued running].include?(run.state["status"]) }
        sleep 0.02
      rescue Giraffe::RunLocked
        sleep 0.02
      end
    end
  end

  def test_background_returns_before_the_first_model_call_and_retries_share_the_writer
    File.delete(@script)
    File.mkfifo(@script, 0o600)
    # A foreground launcher would still be waiting on the script FIFO.
    replies = Timeout.timeout(12) { 2.times.map { Thread.new { cli(*start_args) } }.map(&:value) }
    assert_equal replies.first, replies.last
    assert_equal "accepted", replies.first["status"]
    path = replies.first["path"]
    assert_equal [path], Dir[File.join(@root, "*", "run.jsonl")]
    assert_raises(Giraffe::RunLocked) { Giraffe::Run.load(path).lock { flunk } }
    assert_match(/active harness/, rejected("resume", path, "--background"))
    Timeout.timeout(10) { File.write(@script, JSON.generate(triage: [{questions: ["Where?"]}])) }
    run = settled(path)
    assert_equal "Where?", run.state.dig("questions", 0, "text")
    assert_equal 1, run.state.dig("runtime", "script_positions", "triage")
    assert_equal replies.first, cli(*start_args)
    File.write(@ticket, JSON.generate(id: "DEMO-18", title: "Another", description: "Ticket"))
    assert_match(/different command/, rejected(*start_args))
  end

  def test_answer_and_background_resume_use_revision_and_request_identity
    path = cli(*start_args)["path"]
    run = settled(path)
    question = run.state.fetch("questions").first.fetch("id")
    revision = run.state.fetch("revision").to_s
    assert_match(/stale revision/, rejected("answer", path, question, "Ada", "--expected-revision", "0"))
    args = ["answer", path, question, "Ada", "--expected-revision", revision, "--request-id", "reply"]
    answered = cli(*args)
    assert_equal answered, cli(*args)
    assert_match(/different command/, rejected(*args.map { |arg| arg == "Ada" ? "Bob" : arg }))
    %w[resume sync cancel].each do |command|
      assert_match(/stale revision/, rejected(command, path, "--expected-revision", revision))
    end
    assert_match(/stale revision/, rejected("resume", path, "--background", "--expected-revision", revision))
    refute run.cancel_requested?
    assert_equal answered["graph"], cli("graph", path)
    args = ["resume", path, "--background", "--request-id", "continue", "--expected-revision", answered.dig("graph", "revision").to_s]
    handle = cli(*args)
    assert_equal "Which language?", settled(path).state.dig("questions", 0, "text")
    assert_equal handle, cli(*args)
    assert_equal 2, settled(path).state.dig("runtime", "script_positions", "triage")
  end

  def test_dry_run_and_invalid_requests_create_nothing
    assert_equal "dry_run", cli(*start_args, "--dry-run")["status"]
    assert_match(/invalid request/, rejected(*start_args[0...-1], "../other"))
    refute File.exist?(@root)
  end

  def test_a_stale_background_resume_cannot_pause_a_queued_run
    run = Giraffe::Run.start(Giraffe::Config.load(@config), ticket: JSON.parse(File.read(@ticket)), deferred: true)
    assert_equal "queued", run.state["status"]
    assert_match(/stale revision/, rejected("resume", run.path, "--background", "--expected-revision", "0"))
    assert_equal run.state, Giraffe::Run.load(run.path).state
  end

  def test_a_delayed_writer_cannot_start_after_its_launch_was_paused
    controller = Giraffe::Controller.new(background: true, request_id: "late")
    expected = nil
    timeout = lambda do |_run, revision|
      expected = revision
      raise Giraffe::Error, "background startup timed out"
    end
    Giraffe::Background.stub(:handoff, timeout) do
      assert_raises(Giraffe::Error) { controller.start(Giraffe::Config.load(@config), ticket: JSON.parse(File.read(@ticket))) }
    end
    late = Giraffe::Run.load(controller.run.path)
    assert_equal "paused", late.state["status"]
    error = assert_raises(Giraffe::Error) { Giraffe::Harness.new(late).run(expected_revision: expected) }
    assert_match(/stale revision/, error.message)
    assert_equal %w[run_start pause], late.events.map { |event| event["e"] }
  end

  def test_the_writer_must_deliver_its_acknowledgement_before_starting
    run = Giraffe::Run.start(Giraffe::Config.load(@config), ticket: JSON.parse(File.read(@ticket)), deferred: true)
    IO.pipe do |reader, writer|
      reader.close
      Process.stub(:setsid, 1) do
        assert_raises(Giraffe::Error) { Giraffe::Background.new(writer).execute(run.path, expected_revision: run.state["revision"]) }
      end
    end
    assert_equal ["run_start"], run.events.map { |event| event["e"] }
  end

  def test_cancel_during_the_sync_after_a_question_is_settled_when_the_writer_exits
    database = File.join(@dir, "runs.sqlite3")
    File.write(@config, JSON.generate(@settings.merge(store: "mirrored", backend: "sqlite", database: database)))
    run = Giraffe::Run.start(Giraffe::Config.load(@config), ticket: JSON.parse(File.read(@ticket)))
    run.define_singleton_method(:sync) do
      Giraffe::Run.load(path).cancel(expected_revision: state["revision"]) if state["status"] == "waiting_for_answers"
      super()
    end
    Giraffe::Harness.new(run).run
    assert run.cancel_requested?
    assert_equal "cancelled", Giraffe::Run.load(run.path).state["status"]
    restored = cli("restore", run.id, "--database", database, "--ticket", "DEMO-17", "--destination", File.join(@dir, "cancelled"))
    assert_equal "cancelled", cli("status", restored["path"])["status"]
    assert_match(/cancelled/, rejected("answer", restored["path"], run.state["questions"].first["id"], "Hello"))
    assert_equal run.state["revision"], run.store.sync_status["revision"]
    assert_equal "cancelled", cli("resume", run.path)["status"]
  end

  def test_cancelling_an_idle_mirrored_run_updates_the_checkpoint
    database = File.join(@dir, "runs.sqlite3")
    File.write(@config, JSON.generate(@settings.merge(store: "mirrored", backend: "sqlite", database: database)))
    run = settled(cli(*start_args)["path"])
    assert_equal "cancelled", cli("cancel", run.path)["status"]
    restored = cli("restore", run.id, "--database", database, "--ticket", "DEMO-17", "--destination", File.join(@dir, "restored"))
    assert_equal "cancelled", cli("status", restored["path"])["status"]
  end

  def test_direct_cli_mutations_against_a_restored_run_fail_without_creating_files
    database = File.join(@dir, "runs.sqlite3")
    File.write(@config, JSON.generate(@settings.merge(store: "mirrored", backend: "sqlite", database: database)))
    run = Giraffe::Run.start(Giraffe::Config.load(@config), ticket: JSON.parse(File.read(@ticket)))
    Giraffe::Harness.new(run).run
    assert_equal "waiting_for_answers", run.state["status"]
    assert run.sync["synced"]

    restored_root = File.join(@dir, "inspected-runs")
    dest = File.join(restored_root, run.id)
    restored = cli("restore", run.id, "--database", database, "--ticket", "DEMO-17", "--destination", dest)
    before = Dir.glob(File.join(dest, "**", "*"), File::FNM_DOTMATCH)
                .reject { |p| %w[. ..].include?(File.basename(p)) }
                .sort.to_h { |p| [p, File.file?(p) ? File.binread(p) : :dir] }

    question_id = run.state["questions"].first["id"]
    [
      ["cancel", restored["path"]],
      ["answer", restored["path"], question_id, "Hello"],
      ["resume", restored["path"]],
      ["sync", restored["path"]]
    ].each do |argv|
      assert_match(/read-only/, rejected(*argv))
    end

    after = Dir.glob(File.join(dest, "**", "*"), File::FNM_DOTMATCH)
               .reject { |p| %w[. ..].include?(File.basename(p)) }
               .sort.to_h { |p| [p, File.file?(p) ? File.binread(p) : :dir] }
    assert_equal before, after, "rejected CLI mutations must create no lock, receipt, or cancellation marker"
    observed = Giraffe::Observer.new(restored_root).read(run.id).fetch("run")
    assert_equal false, observed["cancel_requested"]
    assert_equal 1, observed["questions"].length
  end

  def test_unclaimed_job_is_paused_and_an_interrupted_request_cannot_create_another
    controller = Giraffe::Controller.new(background: true, request_id: "lost")
    config = Giraffe::Config.load(@config)
    ticket = JSON.parse(File.read(@ticket))
    Giraffe::Background.stub(:spawn_writer, ->(*) { raise Errno::EAGAIN }) do
      assert_raises(Errno::EAGAIN) { controller.start(config, ticket: ticket) }
    end
    path = controller.run.path
    assert_equal "paused", Giraffe::Run.load(path).state["status"]
    error = assert_raises(Giraffe::Error) { controller.start(config, ticket: ticket) }
    assert_includes error.message, controller.run.id
    assert_equal [path], Dir[File.join(@root, "*", "run.jsonl")]
    assert_equal "waiting_for_answers", cli("resume", path)["status"]
  end

  def test_cancelled_questions_cannot_be_answered
    path = cli(*start_args)["path"]
    run = settled(path)
    question = run.state.fetch("questions").first.fetch("id")
    revision = run.state.fetch("revision").to_s
    assert_equal "cancelled", cli("cancel", path, "--expected-revision", revision)["status"]
    assert_match(/cancelled/, rejected("answer", path, question, "Hello"))
    assert_equal "cancelled", cli("status", path)["status"]
  end

  def test_queued_run_mirrors_its_first_records_and_can_be_restored
    database = File.join(@dir, "runs.sqlite3")
    File.write(@config, JSON.generate(@settings.merge(store: "mirrored", backend: "sqlite", database: database)))
    run = settled(cli(*start_args)["path"])
    assert run.store.sync_status["synced"], run.store.sync_status.inspect
    restored = cli("restore", run.id, "--database", database, "--ticket", "DEMO-17", "--destination", File.join(@dir, "restored"))
    assert_equal run.events, Giraffe::Run.load(restored["path"]).events
    assert_equal run.state["questions"], cli("status", restored["path"])["questions"]
  end

  def test_detached_errors_are_visible_and_recoverable
    File.write(@script, "{}")
    path = cli(*start_args)["path"]
    run = settled(path)
    assert_equal "paused", run.state["status"]
    assert_match(/no scripted step/, run.state["error"])
    File.write(@script, JSON.generate(triage: [{questions: ["Where?"]}]))
    assert_equal "waiting_for_answers", cli("resume", path)["status"]
    assert_equal "cancelled", cli("cancel", path)["status"]
  end
end
