# frozen_string_literal: true

module HarnessRecoveryFixture
  include HarnessConstants
  include HarnessDoubles

  # Stops the process the way a kill would, as the node's attempt is about to end.
  private def crash_as_attempt_finishes(run, node:)
    complete = run.coordinator.method(:complete)
    run.coordinator.define_singleton_method(:complete) do |name, *rest, **options|
      raise Crash if name == node
      complete.call(name, *rest, **options)
    end
  end

  # The same, as an artifact of the family is about to be put.
  private def crash_as_artifact_is_put(run, family:)
    put = run.coordinator.method(:put_artifact)
    run.coordinator.define_singleton_method(:put_artifact) do |metadata, **options|
      raise Crash if metadata["family"] == family
      put.call(metadata, **options)
    end
  end

  # A process that dies the moment the coordinator has recorded an artifact of the family. Whatever a step puts ends
  # there, so this holds whether it reaches the coordinator through a mixin of the harness or through a step object.
  private def crash_after_putting(run, family:)
    original_put_artifact = run.coordinator.method(:put_artifact)
    run.coordinator.define_singleton_method(:put_artifact) do |metadata, *rest, **options|
      original_put_artifact.call(metadata, *rest, **options).tap { raise Crash if metadata["family"] == family }
    end
  end

  # A BUILD that was killed after it saved its review and before it put its manifest. Its checks pass until a flag
  # file says otherwise: one makes them fail, and the other makes them rewrite a file they were only to run against.
  private def build_crashed_after_its_review
    failing, rewriting, run = read_failing
    assert_failing(run: run, failing: failing, rewriting: rewriting)
  end

  private def read_failing
    failing, rewriting = %w[checks-fail checks-rewrite].map { |name| File.join(tmp, name) }
    check = "exit 1 if File.exist?(#{failing.inspect}); File.write('app.rb', \"puts 'fixed'\\n# rewritten\\n\") if File.exist?(#{rewriting.inspect}); " \
            "abort 'wrong' unless File.read('app.rb').include?('fixed')"
    run = start(checks: [[RbConfig.ruby, "-e", check]])
    [failing, rewriting, run]
  end

  private def assert_failing(run:, failing:, rewriting:)
    crash_after_putting(run, family: "self_review")
    runner = Giraffe::Runners::Scripted.new(script)
    assert_raises(Crash) { execute(run, data: runner) }
    [Giraffe::Run.load(run.path), runner, failing, rewriting]
  end

  # A BUILD whose first writer call edits a tracked file, adds an untracked one, and then stops as `how` says.
  private def build_paused_with_edits(how, mode: nil, edit: true)
    run, runner = recovery_read_runner(edit: edit, how: how, mode: mode)
    how == :max_turns ? assert_max_turns_stop(run, runner: runner) : answer_interrupted_build(run, runner: runner)
    [Giraffe::Run.load(run.path), runner]
  end

  private def assert_max_turns_stop(run, runner:)
    assert_raises(Giraffe::MaxTurns) { execute(run, data: runner) }
  end

  private def answer_interrupted_build(run, runner:)
    execute(run, data: runner)
    run.answer(run.state["questions"].first["id"], text: "Use fixed")
  end

  private def recovery_read_runner(edit:, how:, mode:)
    stopping = lambda do |request|
      prepare_edit(edit: edit, request: request, how: how)
    end
    run, runner = scripted_interrupted_build(stopping: stopping, mode: mode)
    [run, runner]
  end

  private def prepare_edit(edit:, request:, how:)
    prepare_edit_for_prepare_edit(edit: edit, request: request, how: how)
    {"output" => {"questions" => ["Which greeting exactly?"]}}
  end

  private def prepare_edit_for_prepare_edit(edit:, request:, how:)
    if edit
      File.write(File.join(request[:cwd], "app.rb"), "puts 'partial'\n")
      File.write(File.join(request[:cwd], "notes.txt"), "half done\n")
    end
    raise Giraffe::MaxTurns, "error_max_turns" if how == :max_turns
  end

  private def scripted_interrupted_build(stopping:, mode:)
    data = script.merge("build" => [stopping, script["build"].first])
    run = start
    run.checkpoint("build_recovery", value: {"mode" => mode}) if mode
    runner = Giraffe::Runners::Scripted.new(data)
    [run, runner]
  end

  private def recover(run, **options) = Giraffe::ResumeRecovery.new(run, options: options).call

  private def dirty_refusal(tree) = "worktree is dirty; inspect or restore interrupted work before resuming: #{tree}"

  # A BUILD killed after the writer's commit, before it was checkpointed. The commit is the only trace of the batch.
  private def build_crashed_after_a_commit
    run, original_checkpoint_entry = read_original_checkpoint_entry
    runner = read_runner_for_build_crashed_commit(run: run, original_checkpoint_entry: original_checkpoint_entry)
    recovery_assert_runner(run: run, runner: runner)
  end

  private def read_original_checkpoint_entry
    run = start
    original_checkpoint_entry = run.method(:checkpoint_entry)
    [run, original_checkpoint_entry]
  end

  private def read_runner_for_build_crashed_commit(run:, original_checkpoint_entry:)
    run.define_singleton_method(:checkpoint_entry) do |section, key:, value:|
      raise Crash if section == "build_commits"
      original_checkpoint_entry.call(section, key: key, value: value)
    end
    runner = Giraffe::Runners::Scripted.new(script)
  end

  private def recovery_assert_runner(run:, runner:)
    assert_raises(Crash) { execute(run, data: runner) }
    [Giraffe::Run.load(run.path), runner]
  end
end
