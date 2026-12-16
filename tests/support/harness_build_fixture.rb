# frozen_string_literal: true

module HarnessBuildFixture
  include HarnessConstants
  include HarnessDoubles

  # What a step put under a family, read from the file the coordinator holds it in.
  private def kept_artifact(run, family:)
    record = run.coordinator.snapshot["artifacts"].find { |row| row["family"] == family && row["status"] == "current" }
    JSON.parse(File.read(File.join(run.directory, record["content_ref"])))
  end

  private def edit(summary, content:) = {"output" => {"questions" => [], "summary" => summary}, "writes" => {"app.rb" => content}}

  # One more BUILD, review and audit round for each entry, as the fix after a red VERIFY.
  private def with_fix_rounds(data, count:, writes: {})
    data["build"] += Array.new(count) { {"output" => {"questions" => [], "summary" => "Addressed the failure"}, "writes" => writes} }
    data["review"] *= count + 1
    data["audit"] *= count + 1
    data
  end

  private def build_worktree(run) = File.join(run.directory, "worktree")

  private def build_attempt(run) = run.coordinator.snapshot["attempts"].find { |_id, row| row["node"] == "BUILD" }.first

  private def build_record(run, family:) = run.coordinator.snapshot["artifacts"].find { |row| row["family"] == family && row["status"] == "current" }

  private def build_content_path(run, family:) = File.join(run.directory, build_record(run, family: family)["content_ref"])

  private def build_content(run, family:) = JSON.parse(File.read(build_content_path(run, family: family)))

  # What the model was told: the last line of a prompt is the JSON of everything that is not instructions.
  private def build_inputs(call) = JSON.parse(call[:prompt].lines.last).fetch("inputs")

  private def build_subjects(run)
    git.call(build_worktree(run), "log", "--reverse", "--format=%s", "#{run.state.dig('runtime', 'base_sha')}..HEAD").lines.map(&:strip)
  end

  private def blocking_finding = {"id" => "greeting", "severity" => "blocking", "file" => "app.rb", "reason" => "Adjust the greeting"}

  # A plan unit, a review fix and a verification fix, each reporting what it did.
  private def three_round_script(plan:, review_fix:, verification_fix:)
    data = prepare_plan(plan: plan, review_fix: review_fix, verification_fix: verification_fix)
    build_copy_fixture(data)
  end

  private def prepare_plan(plan:, review_fix:, verification_fix:)
    data = script
    data["build"] = [edit(plan, content: "puts 'wrong'\n"), edit(review_fix, content: "puts 'fixed'\n"), edit(verification_fix, content: "puts 'fixed'\n# adjusted\n")]
    none = {"questions" => [], "summary" => "Nothing left", "findings" => []}
    data["review"] = [{"questions" => [], "summary" => "Needs a fix", "findings" => [blocking_finding]}, none, none]
    data
  end

  private def build_copy_fixture(data)
    unmet = copy(data["audit"][0])
    unmet["clauses"][0] = {"clause_id" => clauses[0], "verdict" => "unmet", "reason" => "Greeting needs another adjustment"}
    data["audit"] = [unmet, data["audit"][0]]
    data
  end

  private def limit_script(reviews, fixes: 3)
    data = prepare_reviews(reviews)
    build_prepare_fixture(data: data, fixes: fixes)
  end

  private def prepare_reviews(reviews)
    data = script
    blocked = {"questions" => [], "summary" => "Needs a fix", "findings" => [blocking_finding]}
    clean = {"questions" => [], "summary" => "No blocking findings", "findings" => []}
    data["review"] = reviews.map { |verdict| verdict.is_a?(Exception) ? verdict : (verdict == :block ? blocked.dup : clean.dup) }
    data
  end

  private def build_prepare_fixture(data:, fixes:)
    data["build"] += Array.new(fixes) { |index| edit("Fix #{index}", content: "puts 'fixed' # fix #{index}\n") }
    data
  end

  private def assert_build_progress(run, review:, fixes:)
    build = build_assert_error(run)
    assert_build_recovery(review: review, fixes: fixes, build: build, run: run)
  end

  private def build_assert_error(run)
    observed = read_run(run.config["runs_dir"], id: run.id)
    build = observed.fetch("nodes").find { |node| node["id"] == "BUILD" }
    assert_equal "paused", build["status"]
    assert_equal run.state["error"], build["reason"]
    build
  end

  private def assert_build_recovery(review:, fixes:, build:, run:)
    assert_equal({"review" => review, "review_limit" => review, "fixes" => fixes}, build["build_round"])
    assert_equal({"reason" => "fix_round_limit", "worktree" => build_worktree(run)}, build["build_recovery"])
  end

  private def build_calls(runner) = runner.calls.select { |call| call[:step] == "build" }
end
