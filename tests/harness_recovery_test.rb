# frozen_string_literal: true

require_relative "support/harness_fixture"

class HarnessInterruptedWorktreeTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_interrupted_writer_keeps_dirty_work_and_stops_on_resume
    run = assert_interrupted_writer_keeps
    assert_interrupted_writer_keeps_for_interrupted_writer_keeps_dirty(run)
  end

  private def assert_interrupted_writer_keeps
    run = start
    data = script
    data["build"] = [lambda { |request| File.write(File.join(request[:cwd], "app.rb"), "unfinished"); raise Giraffe::Error, "interrupted" }]
    assert_raises(Giraffe::Error) { execute(run, data: data) }
    run
  end

  private def assert_interrupted_writer_keeps_for_interrupted_writer_keeps_dirty(run)
    resumed = Giraffe::Run.load(run.path)
    assert_raises(Giraffe::Error) { execute(resumed) }
    assert_empty runner.calls
    assert_equal "unfinished", File.read(File.join(run.directory, "worktree/app.rb"))
  end
end

class HarnessDirtyBuildResumeTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_questions_after_edits_resume_keeping_them_and_tell_the_writer
    resumed, runner, tree = dirty_build_resume_assert_resumed
    assert_resumed_for_questions_edits_resume_keeping(resumed: resumed, runner: runner)
    assert_action(resumed: resumed, tree: tree)
  end

  private def dirty_build_resume_assert_resumed
    resumed, runner = build_paused_with_edits(:questions)
    tree = build_worktree(resumed)
    entry = resumed.state.dig("runtime", "interruptions").values.first
    assert_equal ["open", "questions", ["app.rb"], ["notes.txt"]], entry.values_at("status", "reason", "modified", "untracked")
    [resumed, runner, tree]
  end

  private def assert_resumed_for_questions_edits_resume_keeping(resumed:, runner:)
    execute(resumed, data: runner)
    assert_equal "draft_pr", resumed.state["status"]
    writer = runner.calls.select { |call| call[:step] == "build" }.last
    assert_includes writer[:prompt], "interrupted_edits"
    assert_includes writer[:prompt], "notes.txt"
  end

  private def assert_action(resumed:, tree:)
    assert_equal "resolved", resumed.state.dig("runtime", "interruptions").values.first["status"]
    assert_equal "kept", resumed.state.dig("runtime", "interruptions").values.first["action"]
    assert_equal "", git.call(tree, "status", "--porcelain")
  end

  def test_max_turns_after_edits_resume_proceeds
    resumed, runner = build_paused_with_edits(:max_turns)
    assert_equal "max_turns", resumed.state.dig("runtime", "interruptions").values.first["reason"]
    execute(resumed, data: runner)
    assert_equal "draft_pr", resumed.state["status"]
  end

  def test_discard_resets_tracked_changes_removes_untracked_files_and_records_it
    resumed, runner, tree = assert_resumed_for_discard_resets_tracked_changes
    assert_resumed_with_runtime(resumed: resumed, tree: tree, runner: runner)
  end

  private def assert_resumed_for_discard_resets_tracked_changes
    resumed, runner = build_paused_with_edits(:questions, mode: "discard")
    tree = build_worktree(resumed)
    execute(resumed, data: runner)
    assert_equal "draft_pr", resumed.state["status"]
    [resumed, runner, tree]
  end

  private def assert_resumed_with_runtime(resumed:, tree:, runner:)
    entry = resumed.state.dig("runtime", "interruptions").values.first
    assert_equal ["resolved", "discarded"], entry.values_at("status", "action")
    refute File.exist?(File.join(tree, "notes.txt"))
    refute_includes runner.calls.select { |call| call[:step] == "build" }.last[:prompt], "interrupted_edits"
  end

  def test_a_dirty_tree_with_a_different_head_than_the_interruption_is_refused
    resumed, runner, tree = dirty_build_resume_read_resumed
    assert_resumed_for_dirty_tree_different_head(resumed: resumed, runner: runner, tree: tree)
  end

  private def dirty_build_resume_read_resumed
    resumed, runner = build_paused_with_edits(:questions)
    tree = build_worktree(resumed)
    key = resumed.state.dig("runtime", "interruptions").keys.first
    resumed.checkpoint_entry("interruptions", key: key, value: resumed.state.dig("runtime", "interruptions", key).merge("head" => "0" * 40))
    [resumed, runner, tree]
  end

  private def assert_resumed_for_dirty_tree_different_head(resumed:, runner:, tree:)
    error = assert_raises(Giraffe::Error) { execute(Giraffe::Run.load(resumed.path), data: runner) }
    assert_equal "worktree is dirty; inspect or restore interrupted work before resuming: #{tree}", error.message
  end
end

class HarnessTurnGrantsTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_extra_turns_after_max_turns_grant_a_larger_limit_under_a_new_call_key_without_touching_earlier_calls
    resumed, runner, before = read_resumed_for_extra_turns_max_turns
    pinned = assert_pinned(resumed: resumed, runner: runner)
    after = assert_max_turns(runner: runner, pinned: pinned, resumed: resumed)
    assert_amount(after: after, before: before, resumed: resumed)
  end

  private def read_resumed_for_extra_turns_max_turns
    resumed, runner = build_paused_with_edits(:max_turns)
    before = JSON.parse(JSON.generate(resumed.state.dig("runtime", "calls")))
    [resumed, runner, before]
  end

  private def assert_pinned(resumed:, runner:)
    pinned = Integer(resumed.config["max_turns"])
    recover(resumed, extra_turns: 5)
    execute(resumed, data: runner)
    assert_equal "draft_pr", resumed.state["status"]
    pinned
  end

  private def assert_max_turns(runner:, pinned:, resumed:)
    writers = runner.calls.select { |call| call[:step] == "build" }
    refute writers.first.key?(:max_turns), "the first call ran on the pinned limit"
    assert_equal pinned + 5, writers.last[:max_turns]
    assert_equal pinned, Integer(resumed.config["max_turns"])
    after = resumed.state.dig("runtime", "calls")
  end

  private def assert_amount(after:, before:, resumed:)
    assert_operator after.length, :>, before.length
    before.each { |key, entry| assert_equal JSON.generate(entry), JSON.generate(after[key]), "call #{key} was changed" }
    grant = resumed.state.dig("runtime", "turn_grants").values.first
    assert_equal 5, grant["amount"]
  end

  def test_keeping_and_discarding_together_is_refused
    resumed, = build_paused_with_edits(:questions)
    error = assert_raises(Giraffe::Error) { recover(resumed, keep_edits: true, discard_edits: true) }
    assert_equal "--keep-edits and --discard-edits cannot be used together", error.message
    assert_equal "open", resumed.state.dig("runtime", "interruptions").values.first["status"]
  end
end

class HarnessDiscardInterruptedEditsTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_an_explicit_discard_resets_tracked_files_and_removes_untracked_ones_before_the_writer_runs
    resumed, runner = build_paused_with_edits(:questions)
    tree = build_worktree(resumed)
    entry = resume_discarded_work(resumed)
    assert_mode(entry: entry, resumed: resumed, tree: tree, runner: runner)
  end

  private def resume_discarded_work(resumed)
    writer = DiscardedWorkWriter.new
    recover(resumed, discard_edits: true)
    execute(resumed, data: script.merge("build" => [writer.method(:call)]))
    assert_equal ["puts 'base'\n", false], writer.seen
    resumed.state.dig("runtime", "interruptions").values.first
  end

  class DiscardedWorkWriter
    attr_reader :seen

    def call(request)
      cwd = request[:cwd]
      @seen = [File.read(File.join(cwd, "app.rb")), File.exist?(File.join(cwd, "notes.txt"))]
      File.write(File.join(cwd, "app.rb"), "puts 'fixed'\n")
      {"questions" => [], "summary" => "Updated greeting"}
    end
  end

  private def assert_mode(entry:, resumed:, tree:, runner:)
    assert_equal ["resolved", "discarded"], entry.values_at("status", "action")
    assert_equal ["discard"], resumed.state.dig("runtime", "build_recovery", "history").map { |item| item["mode"] }
    assert_equal "", git.call(tree, "status", "--porcelain")
    refute_includes runner.calls.select { |call| call[:step] == "build" }.last[:prompt], "interrupted_edits"
  end

  def test_a_dirty_tree_with_no_interruption_record_is_still_refused
    tree, error = discard_interrupted_edits_assert_tree
    assert_tree_for_dirty_tree_no_interruption(tree: tree, error: error)
  end

  private def discard_interrupted_edits_assert_tree
    resumed, runner = build_paused_with_edits(:questions)
    tree = build_worktree(resumed)
    resumed.checkpoint("interruptions", value: {})
    error = assert_raises(Giraffe::Error) { execute(Giraffe::Run.load(resumed.path), data: runner) }
    [tree, error]
  end

  private def assert_tree_for_dirty_tree_no_interruption(tree:, error:)
    assert_equal dirty_refusal(tree), error.message
    assert_equal "puts 'partial'\n", File.read(File.join(tree, "app.rb"))
  end

  def test_a_plain_error_after_edits_is_still_refused_on_resume_even_when_discard_is_asked
    resumed = assert_resumed_for_plain_error_edits_still
    assert_resumed_with_interruptions(resumed)
  end

  private def assert_resumed_for_plain_error_edits_still
    run = start
    data = script
    data["build"] = [lambda { |request| File.write(File.join(request[:cwd], "notes.txt"), "x"); raise Giraffe::Error, "writer crashed" }]
    assert_raises(Giraffe::Error) { execute(run, data: data) }
    resumed = Giraffe::Run.load(run.path)
  end

  private def assert_resumed_with_interruptions(resumed)
    assert_empty resumed.state.dig("runtime", "interruptions").to_h
    recover(resumed, discard_edits: true)
    error = assert_raises(Giraffe::Error) { execute(resumed) }
    assert_equal dirty_refusal(build_worktree(resumed)), error.message
    assert File.exist?(File.join(build_worktree(resumed), "notes.txt"))
  end
end

class HarnessDiscardUnitBoundaryTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_discarding_leaves_an_earlier_unit_s_committed_work_alone
    data = discard_unit_boundary_push_fixture
    parking = lambda do |request|
      write_fixture_for_discarding_leaves_earlier_unit(request)
    end
    assert_parking(data: data, parking: parking)
  end

  private def write_fixture_for_discarding_leaves_earlier_unit(request)
    File.write(File.join(request[:cwd], "app.rb"), "puts 'partial'\n")
    File.write(File.join(request[:cwd], "notes.txt"), "half done\n")
    {"output" => {"questions" => ["Which greeting exactly?"]}}
  end

  private def assert_parking(data:, parking:)
    run = discard_unit_boundary_start_run(data: data, parking: parking)
    resumed, tree, committed = read_resumed_for_discarding_leaves_earlier_unit(run)
    assert_resumed_for_discarding_leaves_earlier_unit(resumed: resumed, tree: tree, committed: committed)
    refute File.exist?(File.join(tree, "notes.txt"))
  end

  private def discard_unit_boundary_push_fixture
    data = script
    units = data["plan"][0]["implementation_plan"]["steps"]
    units.push(units[0].merge("id" => "second"))
    data
  end

  private def discard_unit_boundary_start_run(data:, parking:)
    data["build"] = [{"output" => {"questions" => [], "summary" => "First unit"}, "writes" => {"earlier.txt" => "committed\n"}}, parking,
                     {"output" => {"questions" => [], "summary" => "Second unit"}, "writes" => {"app.rb" => "puts 'fixed'\n"}}]
    run = start
    execute(run, data: data)
    run
  end

  private def read_resumed_for_discarding_leaves_earlier_unit(run)
    run.answer(run.state["questions"].first["id"], text: "Use fixed")
    resumed = Giraffe::Run.load(run.path)
    tree = build_worktree(resumed)
    committed = git.head(tree)
    [resumed, tree, committed]
  end

  private def assert_resumed_for_discarding_leaves_earlier_unit(resumed:, tree:, committed:)
    recover(resumed, discard_edits: true)
    execute(resumed, data: runner)
    assert_equal "draft_pr", resumed.state["status"]
    assert_equal "committed\n", File.read(File.join(tree, "earlier.txt"))
    assert_includes git.call(tree, "log", "--format=%H"), committed
  end

  def test_invalid_extra_turns_are_rejected_without_recording_anything
    resumed, room = read_resumed_for_invalid_extra_turns_are
    assert_room(room: room, resumed: resumed)
    assert_equal room, resumed.state.dig("runtime", "turn_grants").values.first["amount"]
  end

  private def read_resumed_for_invalid_extra_turns_are
    resumed, = build_paused_with_edits(:max_turns)
    room = Giraffe::ResumeRecovery::MAX_TURNS - Integer(resumed.config["max_turns"])
    [resumed, room]
  end

  private def assert_room(room:, resumed:)
    [0, -3, 1.5, "4", room + 1].each do |amount|
      assert_raises(Giraffe::Error, "#{amount.inspect} should be refused") { recover(resumed, extra_turns: amount) }
    end
    assert_nil resumed.state.dig("runtime", "turn_grants")
    recover(resumed, extra_turns: room)
  end
end

class HarnessControllerResumeTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_a_plain_resume_through_the_controller_after_questions_with_edits_keeps_them
    resumed, runner = build_paused_with_edits(:questions)
    resume_through_controller(resumed, runner: runner)
    assert_equal "draft_pr", resumed.state["status"]
    assert_includes build_calls(runner).last[:prompt], "interrupted_edits"
    assert_equal ["resolved", "kept"], resumed.state.dig("runtime", "interruptions").values.first.values_at("status", "action")
  end

  def test_extra_turns_through_the_controller_after_max_turns_with_a_clean_tree
    resumed, runner = assert_resumed_for_extra_turns_through_controller
    assert_resume(resumed: resumed, runner: runner)
  end

  private def assert_resumed_for_extra_turns_through_controller
    resumed, runner = build_paused_with_edits(:max_turns, edit: false)
    entry = resumed.state.dig("runtime", "interruptions").values.first
    assert_equal ["open", "max_turns", [], []], entry.values_at("status", "reason", "modified", "untracked")
    resume_through_controller(resumed, runner: runner, extra_turns: 7)
    [resumed, runner]
  end

  private def assert_resume(resumed:, runner:)
    assert_equal "draft_pr", resumed.state["status"]
    assert_equal Integer(resumed.config["max_turns"]) + 7, build_calls(runner).last[:max_turns]
    grant = resumed.state.dig("runtime", "turn_grants").values.first
    assert_equal [7], grant["grants"].map { |item| item["amount"] }
    assert grant["grants"].first["resume"]
  end

  def test_extra_turns_through_the_controller_after_max_turns_with_edits_keep_them
    resumed, runner = build_paused_with_edits(:max_turns)
    resume_through_controller(resumed, runner: runner, keep_edits: true, extra_turns: 5)
    assert_equal "draft_pr", resumed.state["status"]
    assert_includes build_calls(runner).last[:prompt], "notes.txt"
    assert_equal Integer(resumed.config["max_turns"]) + 5, build_calls(runner).last[:max_turns]
  end
end

class HarnessControllerDiscardTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_discard_through_the_controller_removes_the_edits_and_records_the_resume
    resumed = assert_resumed_for_discard_through_controller_removes
    assert_mode_for_discard_through_controller_removes(resumed)
  end

  private def assert_resumed_for_discard_through_controller_removes
    resumed, runner = build_paused_with_edits(:max_turns)
    resume_through_controller(resumed, runner: runner, discard_edits: true)
    assert_equal "draft_pr", resumed.state["status"]
    refute File.exist?(File.join(build_worktree(resumed), "notes.txt"))
    resumed
  end

  private def assert_mode_for_discard_through_controller_removes(resumed)
    assert_equal ["resolved", "discarded"], resumed.state.dig("runtime", "interruptions").values.first.values_at("status", "action")
    assert_equal ["discard"], resumed.state.dig("runtime", "build_recovery", "history").map { |item| item["mode"] }
  end

  def test_a_plain_resume_after_an_earlier_discard_goes_back_to_keeping_edits
    resumed, runner = assert_resumed_for_plain_resume_earlier_discard
    assert_mode_for_plain_resume_earlier_discard(resumed: resumed, runner: runner)
  end

  private def assert_resumed_for_plain_resume_earlier_discard
    resumed, runner = build_paused_with_edits(:questions)
    recover(resumed, discard_edits: true)
    assert_equal "discard", resumed.state.dig("runtime", "build_recovery", "mode")
    resume_through_controller(resumed, runner: runner)
    [resumed, runner]
  end

  private def assert_mode_for_plain_resume_earlier_discard(resumed:, runner:)
    assert_equal "draft_pr", resumed.state["status"]
    assert_includes build_calls(runner).last[:prompt], "interrupted_edits"
    assert_equal ["resolved", "kept"], resumed.state.dig("runtime", "interruptions").values.first.values_at("status", "action")
    assert_equal ["discard", "keep"], resumed.state.dig("runtime", "build_recovery", "history").map { |item| item["mode"] }
  end

  def test_the_controller_refuses_bad_recovery_requests_before_recording_anything
    resumed, revision = read_resumed_for_controller_refuses_bad_recovery
    controller_discard_assert_revision(resumed: resumed, revision: revision)
    assert_nil resumed.state.dig("runtime", "build_recovery")
  end

  private def read_resumed_for_controller_refuses_bad_recovery
    resumed, = build_paused_with_edits(:questions)
    revision = resumed.state["revision"]
    [resumed, revision]
  end

  private def controller_discard_assert_revision(resumed:, revision:)
    [[{keep_edits: true, discard_edits: true}, "resume"], [{extra_turns: 5}, "resume"], [{extra_turns: 0}, "resume"],
     [{extra_turns: 500}, "resume"], [{discard_edits: true}, "cancel"]].each do |options, command|
      assert_raises(Giraffe::Error, options.inspect) { Giraffe::Controller.new(options).change(resumed, command: command, args: []) }
    end
    assert_equal revision, resumed.state["revision"]
  end
end

class HarnessRecoveryAdmissionTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_extra_turns_need_a_unit_that_stopped_on_max_turns
    resumed, = build_paused_with_edits(:questions)
    error = assert_raises(Giraffe::Error) { recover(resumed, extra_turns: 5) }
    assert_equal "--extra-turns requires a unit paused on max_turns", error.message
  end

  def test_unexpected_manual_edits_outside_interruption_are_refused_on_keep_and_discard
    resumed, runner, tree = assert_resumed_for_unexpected_manual_edits_outside_2
    assert_resumed_for_unexpected_manual_edits_outside_3(resumed: resumed, runner: runner, tree: tree)
  end

  private def assert_resumed_for_unexpected_manual_edits_outside_2
    resumed, runner = read_resumed_for_unexpected_manual_edits_outside
    tree, keep_error = assert_tree_for_unexpected_manual_edits_outside(resumed: resumed, runner: runner)
    assert_keep_error(keep_error: keep_error, tree: tree)
    [resumed, runner, tree]
  end

  private def assert_resumed_for_unexpected_manual_edits_outside_3(resumed:, runner:, tree:)
    resumed, discard_error = assert_resumed_for_unexpected_manual_edits_outside(resumed: resumed, runner: runner)
    assert_discard_error(discard_error: discard_error, tree: tree)
    assert_tree_with_partial(tree: tree, resumed: resumed)
    assert_resumed_with_draft_pr(resumed: resumed, runner: runner, tree: tree)
  end

  private def read_resumed_for_unexpected_manual_edits_outside
    File.write(File.join(repo, "other.rb"), "puts 'other'\n")
    git.commit(repo, message: "add other")
    git.call(repo, "push", "origin", "main")
    resumed, runner = build_paused_with_edits(:questions)
    [resumed, runner]
  end

  private def assert_tree_for_unexpected_manual_edits_outside(resumed:, runner:)
    tree = build_worktree(resumed)
    File.write(File.join(tree, "manual.txt"), "handwritten\n")
    File.write(File.join(tree, "other.rb"), "puts 'manual'\n")

    keep_error = assert_raises(Giraffe::Error) { execute(Giraffe::Run.load(resumed.path), data: runner) }
    [tree, keep_error]
  end

  private def assert_keep_error(keep_error:, tree:)
    assert_includes keep_error.message, dirty_refusal(tree)
    assert_includes keep_error.message, "manual.txt"
    assert_includes keep_error.message, "other.rb"
    assert_equal "handwritten\n", File.read(File.join(tree, "manual.txt"))
    assert_equal "puts 'manual'\n", File.read(File.join(tree, "other.rb"))
  end

  private def assert_resumed_for_unexpected_manual_edits_outside(resumed:, runner:)
    assert_equal "open", Giraffe::Run.load(resumed.path).state.dig("runtime", "interruptions").values.first["status"]

    resumed = Giraffe::Run.load(resumed.path)
    recover(resumed, discard_edits: true)
    discard_error = assert_raises(Giraffe::Error) { execute(Giraffe::Run.load(resumed.path), data: runner) }
    [resumed, discard_error]
  end

  private def assert_discard_error(discard_error:, tree:)
    assert_includes discard_error.message, dirty_refusal(tree)
    assert_includes discard_error.message, "manual.txt"
    assert_includes discard_error.message, "other.rb"
    assert_equal "handwritten\n", File.read(File.join(tree, "manual.txt"))
    assert_equal "puts 'manual'\n", File.read(File.join(tree, "other.rb"))
  end

  private def assert_tree_with_partial(tree:, resumed:)
    assert_equal "puts 'partial'\n", File.read(File.join(tree, "app.rb"))
    assert File.exist?(File.join(tree, "notes.txt"))
    assert_equal "open", Giraffe::Run.load(resumed.path).state.dig("runtime", "interruptions").values.first["status"]

    File.delete(File.join(tree, "manual.txt"))
    git.call(tree, "checkout", "--", "other.rb")
  end

  private def assert_resumed_with_draft_pr(resumed:, runner:, tree:)
    execute(Giraffe::Run.load(resumed.path), data: runner)
    assert_equal "draft_pr", Giraffe::Run.load(resumed.path).state["status"]
    refute File.exist?(File.join(tree, "notes.txt"))
  end

  def test_clean_max_turns_pause_refuses_unexpected_manual_edits_on_resume
    resumed, runner, tree = read_resumed_for_clean_max_turns_pause

    resumed = assert_resumed_for_clean_max_turns_pause(resumed: resumed, runner: runner, tree: tree)
    assert_resumed_for_clean_max_turns_pause_2(resumed: resumed, runner: runner, tree: tree)
  end

  private def read_resumed_for_clean_max_turns_pause
    resumed, runner = build_paused_with_edits(:max_turns, edit: false)
    tree = build_worktree(resumed)
    File.write(File.join(tree, "manual.txt"), "do not touch\n")
    [resumed, runner, tree]
  end

  private def assert_resumed_for_clean_max_turns_pause(resumed:, runner:, tree:)
    keep_error = assert_raises(Giraffe::Error) { execute(Giraffe::Run.load(resumed.path), data: runner) }
    assert_includes keep_error.message, dirty_refusal(tree)
    assert_includes keep_error.message, "manual.txt"
    assert_equal "do not touch\n", File.read(File.join(tree, "manual.txt"))

    resumed = Giraffe::Run.load(resumed.path)
  end

  private def assert_resumed_for_clean_max_turns_pause_2(resumed:, runner:, tree:)
    recover(resumed, discard_edits: true)
    discard_error = assert_raises(Giraffe::Error) { execute(Giraffe::Run.load(resumed.path), data: runner) }
    assert_includes discard_error.message, dirty_refusal(tree)
    assert_includes discard_error.message, "manual.txt"
    assert_equal "do not touch\n", File.read(File.join(tree, "manual.txt"))
  end
end

class HarnessRecoverStagedEditsTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_discard_reverts_only_recorded_paths_including_staged_edits_without_touching_ignored_files
    recover_staged_edits_write_fixture
    stopping = lambda do |request|
      write_fixture_for_discard_reverts_only_recorded(request)
    end
    assert_stopping(stopping)
  end

  private def write_fixture_for_discard_reverts_only_recorded(request)
    write_fixture_for_write_fixture_for_discard(request)
    {"output" => {"questions" => ["Which greeting exactly?"]}}
  end

  private def write_fixture_for_write_fixture_for_discard(request)
    File.write(File.join(request[:cwd], "app.rb"), "puts 'partial'\n")
    File.write(File.join(request[:cwd], "staged.txt"), "staged new file\n")
    git.call(request[:cwd], "add", "app.rb", "staged.txt")
    FileUtils.mkdir_p(File.join(request[:cwd], "scratch"))
    File.write(File.join(request[:cwd], "scratch/notes.txt"), "half done\n")
  end

  private def assert_stopping(stopping)
    run, runner = recover_staged_edits_read_runner(stopping)
    resumed, tree = read_resumed_for_discard_reverts_only_recorded(run)

    assert_resumed_for_discard_reverts_only_recorded(resumed: resumed, runner: runner, tree: tree)
    assert_tree_for_discard_reverts_only_recorded(tree)
  end

  private def recover_staged_edits_write_fixture
    File.write(File.join(repo, ".gitignore"), "*.log\n")
    git.commit(repo, message: "ignore logs")
    git.call(repo, "push", "origin", "main")
  end

  private def recover_staged_edits_read_runner(stopping)
    data = script.merge("build" => [stopping, script["build"].first])
    run = start
    runner = Giraffe::Runners::Scripted.new(data)
    execute(run, data: runner)
    [run, runner]
  end

  private def read_resumed_for_discard_reverts_only_recorded(run)
    run.answer(run.state["questions"].first["id"], text: "Use fixed")
    resumed = Giraffe::Run.load(run.path)
    tree = build_worktree(resumed)
    File.write(File.join(tree, "local.log"), "keep ignored file\n")
    [resumed, tree]
  end

  private def assert_resumed_for_discard_reverts_only_recorded(resumed:, runner:, tree:)
    recover(resumed, discard_edits: true)
    execute(resumed, data: runner)
    assert_equal "draft_pr", resumed.state["status"]
    refute File.exist?(File.join(tree, "staged.txt"))
    refute File.exist?(File.join(tree, "scratch/notes.txt"))
  end

  private def assert_tree_for_discard_reverts_only_recorded(tree)
    refute Dir.exist?(File.join(tree, "scratch"))
    assert_equal "keep ignored file\n", File.read(File.join(tree, "local.log"))
  end
end

class HarnessDiscardStagedRenamesTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_discard_restores_staged_renames_without_running_checkout_hooks
    marker, run, runner = read_marker_for_discard_restores_staged_renames
    assert_runner_for_discard_restores_staged_renames(run: run, runner: runner, marker: marker)
  end

  private def read_marker_for_discard_restores_staged_renames
    marker = recover_staged_edits_read_marker
    data = configure_scenario
    run, runner = read_runner_for_discard_restores_staged_renames(data: data, marker: marker)
    [marker, run, runner]
  end

  private def assert_runner_for_discard_restores_staged_renames(run:, runner:, marker:)
    resumed, tree, entry = read_resumed_for_discard_restores_staged_renames(run)
    assert_untracked(entry: entry, resumed: resumed, runner: runner)
    recover_staged_edits_assert_marker(marker: marker, tree: tree)
  end

  private def recover_staged_edits_read_marker
    marker = File.join(tmp, "post-checkout-ran")
    hook = File.join(repo, ".git/hooks/post-checkout")
    File.write(hook, "#!/bin/sh\necho ran > #{marker}\n")
    File.chmod(0o755, hook)
    marker
  end

  private def configure_scenario
    stopping = lambda do |request|
      git.call(request[:cwd], "mv", "app.rb", "renamed.rb")
      {"output" => {"questions" => ["Keep the new name?"]}}
    end
    data = script.merge("build" => [stopping, script["build"].first])
  end

  private def read_runner_for_discard_restores_staged_renames(data:, marker:)
    run = start
    runner = Giraffe::Runners::Scripted.new(data)
    execute(run, data: runner)
    FileUtils.rm_f(marker)
    [run, runner]
  end

  private def read_resumed_for_discard_restores_staged_renames(run)
    run.answer(run.state["questions"].first["id"], text: "Revert it")
    resumed = Giraffe::Run.load(run.path)
    tree = build_worktree(resumed)
    entry = resumed.state.dig("runtime", "interruptions").values.first
    [resumed, tree, entry]
  end

  private def assert_untracked(entry:, resumed:, runner:)
    assert_equal %w[app.rb renamed.rb], entry["modified"].sort
    assert_empty entry["untracked"]

    recover(resumed, discard_edits: true)
    execute(resumed, data: runner)
    assert_equal "draft_pr", resumed.state["status"]
  end

  private def recover_staged_edits_assert_marker(marker:, tree:)
    refute File.exist?(marker), "discard must not run repository checkout hooks"
    refute File.exist?(File.join(tree, "renamed.rb"))
    assert_equal "puts 'fixed'\n", File.read(File.join(tree, "app.rb"))
    assert_equal "", git.call(tree, "status", "--porcelain")
  end
end

class HarnessResumeReviewFixTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_kept_review_fix_resumes_the_writer_even_when_partial_edits_already_pass_checks
    stopping_fix = lambda do |request|
      File.write(File.join(request[:cwd], "app.rb"), "puts 'fixed'\n")
      {"output" => {"questions" => ["Should we also log the greeting?"]}}
    end
    assert_stopping_fix_for_kept_review_fix_resumes(stopping_fix)
  end

  private def assert_stopping_fix_for_kept_review_fix_resumes(stopping_fix)
    finishing_fix = lambda do |request|
      File.write(File.join(request[:cwd], "app.rb"), "puts 'fixed'\n# confirmed\n")
      {"questions" => [], "summary" => "Finish greeting fix"}
    end
    assert_stopping_fix(stopping_fix: stopping_fix, finishing_fix: finishing_fix)
  end

  private def assert_stopping_fix(stopping_fix:, finishing_fix:)
    data, run = start_run_for_kept_review_fix_resumes(stopping_fix: stopping_fix, finishing_fix: finishing_fix)
    runner = resume_review_fix_assert_runner(data: data, run: run)

    resumed, writers = assert_resumed_for_kept_review_fix_resumes(run: run, runner: runner)
    tree = assert_tree_for_kept_review_fix_resumes(writers: writers, resumed: resumed)
    resume_review_fix_assert_tree_with_status(tree: tree, resumed: resumed)
  end

  private def start_run_for_kept_review_fix_resumes(stopping_fix:, finishing_fix:)
    data = script
    data["build"] = [edit("Initial draft", content: "puts 'wrong'\n"), stopping_fix, finishing_fix]
    data["review"] = Array.new(2) { {"questions" => [], "summary" => "No blocking findings", "findings" => []} }
    run = start
    [data, run]
  end

  private def resume_review_fix_assert_runner(data:, run:)
    runner = Giraffe::Runners::Scripted.new(data)
    question_id = wait_for_open_question(run, runner: runner)
    run.answer(question_id, text: "No extra log")
    runner
  end

  private def wait_for_open_question(run, runner:)
    execute(run, data: runner)
    assert_equal "waiting_for_answers", run.state["status"]
    run.state["questions"].first["id"]
  end

  private def assert_resumed_for_kept_review_fix_resumes(run:, runner:)
    resumed = Giraffe::Run.load(run.path)
    execute(resumed, data: runner)
    assert_equal "draft_pr", resumed.state["status"]
    writers = build_calls(runner)
    [resumed, writers]
  end

  private def assert_tree_for_kept_review_fix_resumes(writers:, resumed:)
    assert_equal 3, writers.length, "the interrupted review fix must return to the writer before Rounds re-checks"
    assert_includes writers.last[:prompt], "interrupted_edits"
    assert_includes writers.last[:prompt], "failed_checks"
    tree = build_worktree(resumed)
  end

  private def resume_review_fix_assert_tree_with_status(tree:, resumed:)
    assert_equal "", git.call(tree, "status", "--porcelain")
    assert_equal "puts 'fixed'\n# confirmed\n", File.read(File.join(tree, "app.rb"))
    assert_equal ["resolved", "kept"], resumed.state.dig("runtime", "interruptions").values.first.values_at("status", "action")
  end
end

class HarnessResumeBlockingFinalReviewTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_resumed_final_review_fix_reviews_once_and_stops_at_the_limit_when_still_blocking
    data = prepare_resumed_final_review
    assert_resumed_final_review(data)
  end

  private def prepare_resumed_final_review
    stopping_fix = lambda do |request|
      File.write(File.join(request[:cwd], "app.rb"), "puts 'partial'\n")
      {"output" => {"questions" => ["How should the greeting read?"]}}
    end
    data = prepare_stopping_fix_with_fixed(stopping_fix)
  end

  private def prepare_stopping_fix_with_fixed(stopping_fix)
    finishing_fix = lambda do |request|
      File.write(File.join(request[:cwd], "app.rb"), "puts 'fixed'\n# fix 0\n")
      {"questions" => [], "summary" => "Fix greeting"}
    end
    data = prepare_stopping_fix(stopping_fix: stopping_fix, finishing_fix: finishing_fix)
  end

  private def assert_resumed_final_review(data)
    run, runner = assert_runner_for_resumed_final_review_fix(data)
    resumed = assert_resumed_for_resumed_final_review_fix(run: run, runner: runner)
    attempt, commits = resume_review_fix_assert_attempt(runner: runner, resumed: resumed, run: run)
    resume_review_fix_assert_commits(commits: commits, attempt: attempt, resumed: resumed)
  end

  private def prepare_stopping_fix(stopping_fix:, finishing_fix:)
    data = script
    blocked = {"questions" => [], "summary" => "Needs a fix", "findings" => [blocking_finding]}
    data["build"] = [edit("Initial draft", content: "puts 'wrong'\n"), stopping_fix, finishing_fix]
    data["review"] = [blocked.dup, blocked.dup]
    data
  end

  private def assert_runner_for_resumed_final_review_fix(data)
    run = start(max_fix_rounds: 1)
    runner = Giraffe::Runners::Scripted.new(data)
    execute(run, data: runner)
    assert_equal "waiting_for_answers", run.state["status"]
    [run, runner]
  end

  private def assert_resumed_for_resumed_final_review_fix(run:, runner:)
    run.answer(run.state["questions"].first["id"], text: "Use fixed")

    resumed = Giraffe::Run.load(run.path)
    error = assert_raises(Giraffe::Error) { execute(resumed, data: runner) }
    assert_equal "BUILD reached its fix-round limit; the writer remains open for inspection", error.message
    resumed
  end

  private def resume_review_fix_assert_attempt(runner:, resumed:, run:)
    assert_equal 2, calls_to("review").length, "final fix is reviewed once per GIR-78"
    assert_equal 3, build_calls(runner).length, "no extra fix round runs after the final fix fails review"
    attempt = build_attempt(resumed)
    commits = Giraffe::Run.load(run.path).state.dig("runtime", "build_commits")
    [attempt, commits]
  end

  private def resume_review_fix_assert_commits(commits:, attempt:, resumed:)
    assert_includes commits.keys, "build:#{attempt}:fix-0"
    refute_includes commits.keys, "build:#{attempt}:fix-1"
    tree = build_worktree(resumed)
    assert_equal "", git.call(tree, "status", "--porcelain")
    assert_equal ["resolved", "kept"], resumed.state.dig("runtime", "interruptions").values.first.values_at("status", "action")
  end
end

class HarnessFinalFixReviewTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_resumed_final_review_fix_that_passes_final_review_completes_build_with_full_history
    data = prepare_resumed_final_review_for_resumed_final_review_fix
    assert_resumed_final_review_for_resumed_final_review_fix(data)
  end

  private def prepare_resumed_final_review_for_resumed_final_review_fix
    stopping_fix = lambda do |request|
      File.write(File.join(request[:cwd], "app.rb"), "puts 'partial'\n")
      {"output" => {"questions" => ["How should the greeting read?"]}}
    end
    data = prepare_stopping_fix_with_questions(stopping_fix)
  end

  private def prepare_stopping_fix_with_questions(stopping_fix)
    finishing_fix = lambda do |request|
      File.write(File.join(request[:cwd], "app.rb"), "puts 'fixed'\n")
      {"questions" => [], "summary" => "Fix greeting"}
    end
    data = prepare_stopping_fix_for_resumed_final_review_fix(stopping_fix: stopping_fix, finishing_fix: finishing_fix)
  end

  private def assert_resumed_final_review_for_resumed_final_review_fix(data)
    run, runner = assert_runner_with_waiting_for_answers(data)
    resumed = assert_resumed_with_questions(run: run, runner: runner)
    final_fix_review_assert_summary(resumed)
  end

  private def prepare_stopping_fix_for_resumed_final_review_fix(stopping_fix:, finishing_fix:)
    data = script
    data["build"] = [edit("Initial draft", content: "puts 'wrong'\n"), stopping_fix, finishing_fix]
    data["review"] = [{"questions" => [], "summary" => "Needs a fix", "findings" => [blocking_finding]},
                      {"questions" => [], "summary" => "No blocking findings", "findings" => []}]
    data
  end

  private def assert_runner_with_waiting_for_answers(data)
    run = start(max_fix_rounds: 1)
    runner = Giraffe::Runners::Scripted.new(data)
    execute(run, data: runner)
    assert_equal "waiting_for_answers", run.state["status"]
    [run, runner]
  end

  private def assert_resumed_with_questions(run:, runner:)
    run.answer(run.state["questions"].first["id"], text: "Use fixed")

    resumed = Giraffe::Run.load(run.path)
    execute(resumed, data: runner)
    assert_equal "draft_pr", resumed.state["status"]
    resumed
  end

  private def final_fix_review_assert_summary(resumed)
    assert_equal 2, calls_to("review").length
    assert_equal ["Needs a fix", "No blocking findings"], build_content(resumed, family: "self_review")["reviews"].map { |r| r["summary"] }
    assert_equal "", git.call(build_worktree(resumed), "status", "--porcelain")
  end

  def test_resumed_final_review_fix_with_no_net_changes_stops_without_a_new_review
    data = prepare_resumed_final_review_with_fixed
    assert_resumed_final_review_for_resumed_final_review_fix_2(data)
  end

  private def prepare_resumed_final_review_with_fixed
    stopping_fix = lambda do |request|
      File.write(File.join(request[:cwd], "app.rb"), "puts 'fixed'\n# temp\n")
      {"output" => {"questions" => ["Should we change it?"]}}
    end
    data = prepare_stopping_fix_with_summary(stopping_fix)
  end

  private def prepare_stopping_fix_with_summary(stopping_fix)
    unchanged_fix = lambda do |request|
      File.write(File.join(request[:cwd], "app.rb"), "puts 'fixed'\n")
      {"questions" => [], "summary" => "No net change"}
    end
    data = prepare_stopping_fix_with_build(stopping_fix: stopping_fix, unchanged_fix: unchanged_fix)
  end

  private def assert_resumed_final_review_for_resumed_final_review_fix_2(data)
    run, runner = assert_runner_with_status(data)
    resumed = assert_resumed_for_resumed_final_review_fix_2(run: run, runner: runner)
    assert_resumed_with_review(resumed)
  end

  private def prepare_stopping_fix_with_build(stopping_fix:, unchanged_fix:)
    data = script
    data["build"] = [edit("Initial draft", content: "puts 'fixed'\n"), stopping_fix, unchanged_fix]
    data["review"] = [{"questions" => [], "summary" => "Needs a fix", "findings" => [blocking_finding]},
                      {"questions" => [], "summary" => "Missed blocker", "findings" => []}]
    data
  end

  private def assert_runner_with_status(data)
    run = start(max_fix_rounds: 1)
    runner = Giraffe::Runners::Scripted.new(data)
    execute(run, data: runner)
    assert_equal "waiting_for_answers", run.state["status"]
    [run, runner]
  end

  private def assert_resumed_for_resumed_final_review_fix_2(run:, runner:)
    run.answer(run.state["questions"].first["id"], text: "Leave it alone")

    resumed = Giraffe::Run.load(run.path)
    error = assert_raises(Giraffe::Error) { execute(resumed, data: runner) }
    assert_equal "BUILD reached its fix-round limit; the writer remains open for inspection", error.message
    resumed
  end

  private def assert_resumed_with_review(resumed)
    assert_equal 1, calls_to("review").length, "an unchanged final candidate must not be reviewed again"
    assert_equal "", git.call(build_worktree(resumed), "status", "--porcelain")
  end
end

class HarnessReviewQuestionAtLimitTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_final_review_question_after_resumed_fix_does_not_unlock_an_extra_fix_round
    assert_stopping_fix_for_final_review_question_resumed(stopping_fix: method(:pause_review_fix), finishing_fix: method(:finish_review_fix))
  end

  private def pause_review_fix(request)
    File.write(File.join(request[:cwd], "app.rb"), "puts 'partial'\n")
    {"output" => {"questions" => ["How should the greeting read?"]}}
  end

  private def finish_review_fix(request)
    File.write(File.join(request[:cwd], "app.rb"), "puts 'fixed'\n# fix 0\n")
    {"questions" => [], "summary" => "Fix greeting"}
  end

  private def assert_stopping_fix_for_final_review_question_resumed(stopping_fix:, finishing_fix:)
    run, runner, resumed = assert_runner_for_final_review_question_resumed(stopping_fix: stopping_fix, finishing_fix: finishing_fix)
    assert_resumed_for_final_review_question_resumed_2(resumed: resumed, run: run, runner: runner)
  end

  private def assert_runner_for_final_review_question_resumed(stopping_fix:, finishing_fix:)
    data, blocked, question = read_blocked
    clean = read_clean(data: data, stopping_fix: stopping_fix, finishing_fix: finishing_fix)
    run, runner = read_runner_for_final_review_question_resumed(data: data, blocked: blocked, question: question, clean: clean)
    resumed = assert_resumed_for_final_review_question_resumed(run: run, runner: runner)
    [run, runner, resumed]
  end

  private def assert_resumed_for_final_review_question_resumed_2(resumed:, run:, runner:)
    after_question, error = assert_after_question(resumed: resumed, run: run, runner: runner)
    attempt, commits = assert_attempt_for_final_review_question_resumed(error: error, after_question: after_question)
    extra_round = assert_extra_round(commits: commits, attempt: attempt, run: run, runner: runner)
    assert_extra_round_for_final_review_question_resumed(extra_round: extra_round, attempt: attempt)
  end

  private def read_blocked
    data = script
    blocked = {"questions" => [], "summary" => "Needs a fix", "findings" => [blocking_finding]}
    question = {"questions" => ["Is the comment intentional?"]}
    [data, blocked, question]
  end

  private def read_clean(data:, stopping_fix:, finishing_fix:)
    clean = {"questions" => [], "summary" => "No blocking findings", "findings" => []}
    data["build"] = [edit("Initial draft", content: "puts 'wrong'\n"), stopping_fix, finishing_fix, edit("Extra fix", content: "puts 'fixed'\n# fix 1\n")]
    clean
  end

  private def read_runner_for_final_review_question_resumed(data:, blocked:, question:, clean:)
    data["review"] = [blocked.dup, question, blocked.dup, clean]
    run = start(max_fix_rounds: 1)
    runner = Giraffe::Runners::Scripted.new(data)
    execute(run, data: runner)
    [run, runner]
  end

  private def assert_resumed_for_final_review_question_resumed(run:, runner:)
    run.answer(run.state["questions"].first["id"], text: "Use fixed")

    resumed = Giraffe::Run.load(run.path)
    execute(resumed, data: runner)
    assert_equal "waiting_for_answers", resumed.state["status"]
    resumed
  end

  private def assert_after_question(resumed:, run:, runner:)
    refute_nil resumed.state.dig("runtime", "pending_final_review")
    resumed.answer(resumed.state["questions"].first["id"], text: "Yes")

    after_question = Giraffe::Run.load(run.path)
    error = assert_raises(Giraffe::Error) { execute(after_question, data: runner) }
    [after_question, error]
  end

  private def assert_attempt_for_final_review_question_resumed(error:, after_question:)
    assert_equal "BUILD reached its fix-round limit; the writer remains open for inspection", error.message
    assert_nil after_question.state.dig("runtime", "pending_final_review")
    attempt = build_attempt(after_question)
    commits = after_question.state.dig("runtime", "build_commits")
    [attempt, commits]
  end

  private def assert_extra_round(commits:, attempt:, run:, runner:)
    assert_includes commits.keys, "build:#{attempt}:fix-0"
    refute_includes commits.keys, "build:#{attempt}:fix-1", "answering a final review question must not unlock fix-1"

    extra_round = Giraffe::Run.load(run.path)
    execute(extra_round, data: runner)
    extra_round
  end

  private def assert_extra_round_for_final_review_question_resumed(extra_round:, attempt:)
    assert_equal "draft_pr", extra_round.state["status"]
    assert_includes extra_round.state.dig("runtime", "build_commits").keys, "build:#{attempt}:fix-1"
  end
end

class HarnessReviewCandidateBindingTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_build_resumes_a_saved_review_only_onto_the_same_candidate_in_a_clean_tree_that_still_passes
    resumed, runner, failing, rewriting = build_crashed_after_its_review
    candidate = read_candidate(resumed: resumed, runner: runner, failing: failing, rewriting: rewriting)

    assert_resumed_for_build_resumes_saved_review(resumed: resumed, runner: runner, candidate: candidate)
  end

  private def read_candidate(resumed:, runner:, failing:, rewriting:)
    tree, candidate, refuses = review_candidate_binding_read_tree(resumed: resumed, runner: runner)
    review_candidate_binding_commit_fixture(tree: tree, refuses: refuses, candidate: candidate)
    write_fixture_for_build_resumes_saved_review(tree: tree, failing: failing, refuses: refuses, rewriting: rewriting)
    prepare_refuses(refuses: refuses, rewriting: rewriting, tree: tree)
    candidate
  end

  private def assert_resumed_for_build_resumes_saved_review(resumed:, runner:, candidate:)
    manifest = assert_manifest(resumed: resumed, runner: runner)
    review_candidate_binding_assert_exit_code(manifest: manifest, candidate: candidate)
  end

  private def review_candidate_binding_read_tree(resumed:, runner:)
    tree = build_worktree(resumed)
    candidate = git.head(tree)
    refuses = ->(reason) { assert_equal reason, assert_raises(Giraffe::Error) { execute(resumed, data: runner) }.message }

    File.write(File.join(tree, "later.txt"), "work after the review\n")
    [tree, candidate, refuses]
  end

  private def review_candidate_binding_commit_fixture(tree:, refuses:, candidate:)
    git.commit(tree, message: "work after the review")
    refuses["saved BUILD review belongs to a different candidate"]
    git.call(tree, "reset", "--hard", candidate)

    File.write(File.join(tree, "stray.txt"), "left by someone\n")
    refuses["worktree is dirty; inspect or restore interrupted work before resuming: #{tree}"]
  end

  private def write_fixture_for_build_resumes_saved_review(tree:, failing:, refuses:, rewriting:)
    File.delete(File.join(tree, "stray.txt"))

    File.write(failing, "now failing")
    refuses["saved BUILD candidate no longer passes checks"]
    File.delete(failing)

    File.write(rewriting, "now rewriting")
  end

  private def prepare_refuses(refuses:, rewriting:, tree:)
    refuses["read-only step changed the candidate or working tree"]
    File.delete(rewriting)
    git.call(tree, "checkout", "--", "app.rb")
  end

  private def assert_manifest(resumed:, runner:)
    execute(resumed, data: runner)
    assert_equal "draft_pr", resumed.state["status"]
    assert_equal 1, calls_to("review").length, "the saved review needs no further model call"
    manifest = build_content(resumed, family: "build_manifest")
  end

  private def review_candidate_binding_assert_exit_code(manifest:, candidate:)
    assert_equal ["candidate_sha", "base_sha", "steps", "checks"], manifest.keys
    assert_equal [candidate, ["greeting"], [0]], [manifest["candidate_sha"], manifest["steps"], manifest["checks"].map { |check| check["exit_code"] }]
  end
end

class HarnessRecoveredBuildCommitTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_build_takes_up_the_commit_a_crash_left_instead_of_asking_the_writer_again
    resumed, tree, attempt = assert_resumed_for_build_takes_up_commit
    assert_resumed_with_status(resumed: resumed, tree: tree, attempt: attempt)
  end

  private def assert_resumed_for_build_takes_up_commit
    resumed, runner = build_crashed_after_a_commit
    tree, attempt = build_worktree(resumed), build_attempt(resumed)
    assert_empty resumed.state.dig("runtime", "build_commits").to_h
    execute(resumed, data: runner)
    [resumed, tree, attempt]
  end

  private def assert_resumed_with_status(resumed:, tree:, attempt:)
    assert_equal "draft_pr", resumed.state["status"]
    assert_equal 1, calls_to("build").length
    commit = git.call(tree, "log", "--format=%H", "--grep=Giraffe-Unit: build:#{attempt}:greeting")
    assert_equal({"build:#{attempt}:greeting" => commit}, resumed.state.dig("runtime", "build_commits"))
  end

  def test_build_refuses_to_choose_between_two_commits_a_crash_left_for_one_unit
    error = recovered_build_commit_assert_error
    assert_equal "ambiguous recovered BUILD commit", error.message
  end

  private def recovered_build_commit_assert_error
    resumed, runner = build_crashed_after_a_commit
    tree, attempt = build_worktree(resumed), build_attempt(resumed)
    File.write(File.join(tree, "again.txt"), "a second commit for the same unit\n")
    git.commit(tree, message: "Show the requested greeting\n\nGiraffe-Unit: build:#{attempt}:greeting")
    error = assert_raises(Giraffe::Error) { execute(resumed, data: runner) }
  end

  def test_build_crash_recovery_ignores_commits_whose_unit_trailer_only_starts_with_the_unit
    resumed, runner = build_crashed_after_a_commit
    tree, attempt = read_tree_for_build_crash_recovery_ignores(resumed)
    commit = assert_commit(tree: tree, attempt: attempt, resumed: resumed, runner: runner)
    assert_equal({"build:#{attempt}:greeting" => commit}, resumed.state.dig("runtime", "build_commits"))
  end

  private def read_tree_for_build_crash_recovery_ignores(resumed)
    tree, attempt = build_worktree(resumed), build_attempt(resumed)
    File.write(File.join(tree, "docs.txt"), "docs\n")
    git.commit(tree, message: "Document greeting\n\nGiraffe-Unit: build:#{attempt}:greeting-docs")
    File.write(File.join(tree, "tests.txt"), "tests\n")
    [tree, attempt]
  end

  private def assert_commit(tree:, attempt:, resumed:, runner:)
    git.commit(tree, message: "Test greeting\n\nGiraffe-Unit: build:#{attempt}:greeting-tests")
    execute(resumed, data: runner)
    assert_equal "draft_pr", resumed.state["status"]
    assert_equal 1, calls_to("build").length
    commit = git.call(tree, "log", "--format=%H", "--grep=Giraffe-Unit: build:#{attempt}:greeting$").lines.first.strip
  end
end
