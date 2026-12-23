# frozen_string_literal: true

module HarnessRefusalFixture
  include HarnessConstants
  include HarnessDoubles

  private def refusal_in(call) = JSON.parse(call[:prompt].lines.last)["previous_output_refused_because"]

  # A refused output stays billed, is asked again once with the refusal reason, and succeeds without pausing.
  RefusedResponse = Data.define(:output, :reason)

  private def assert_resume_asks_again(role, data:, refusal:, **overrides)
    runner, run = refusal_read_runner(data: data, role: role, refused: refusal.output, overrides: overrides)
    asked = assert_asked(run: run, runner: runner, role: role)
    assert_asked_for_assert_resume_asks_again(asked: asked, reason: refusal.reason, run: run)
  end

  private def refusal_read_runner(data:, role:, refused:, overrides:)
    data[role] = [{"output" => refused, "cost_usd" => 0.25}, data.fetch(role).first]
    runner = Giraffe::Runners::Scripted.new(data)
    run = data.key?("reproduce") ? start_bug(**overrides) : start(**overrides)
    execute(run, data: runner)
    [runner, run]
  end

  private def assert_asked(run:, runner:, role:)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 0.25, spent(run)
    asked = runner.calls.select { |call| call[:step] == role }
    assert_equal 2, asked.length
    asked
  end

  private def assert_asked_for_assert_resume_asks_again(asked:, reason:, run:)
    assert_nil refusal_in(asked.first)
    assert_match(reason, refusal_in(asked.last))
    run
  end

  private def assert_mutation_refused(patch, reason: /existing production source only/)
    data = bug_script
    refused = copy(data["spec_audit"][0])
    refused["specs"][0]["patch"] = patch
    assert_resume_asks_again("spec_audit", data: data, refusal: RefusedResponse.new(output: refused, reason: reason))
  end

  # Each invocation retries a refusal once, so two refusals pause on the second reason and an odd final refusal
  # retries straight into the accepted output on resume.
  private def assert_refused_in_turn(role, data:, refusals:, **overrides)
    runner, run = read_runner_for_assert_refused_turn(data: data, role: role, refusals: refusals, overrides: overrides)
    refusals.each_slice(2) do |pair|
      prepare_pair(pair: pair, run: run, runner: runner)
    end
    refusal_assert_runner(run: run, runner: runner, role: role, refusals: refusals)
  end

  private def prepare_pair(pair:, run:, runner:)
    if pair.size == 2
      assert_match(pair.last.last, assert_raises(Giraffe::InvalidOutput) { execute(run, data: runner) }.message)
    else
      execute(run, data: runner)
    end
  end

  private def refusal_assert_runner(run:, runner:, role:, refusals:)
    asked = assert_asked_for_assert_refused_turn(run: run, runner: runner, role: role, refusals: refusals)
    assert_asked_for_assert_refused_turn_2(asked: asked, refusals: refusals)
  end

  private def read_runner_for_assert_refused_turn(data:, role:, refusals:, overrides:)
    good = data.fetch(role).first
    data[role] = refusals.map { |output, _reason| {"output" => output, "cost_usd" => 0.25} } << good
    runner = Giraffe::Runners::Scripted.new(data)
    run = start_bug(**overrides)
    [runner, run]
  end

  private def assert_asked_for_assert_refused_turn(run:, runner:, role:, refusals:)
    execute(run, data: runner) unless run.state["status"] == "draft_pr"
    assert_equal "draft_pr", run.state["status"]
    asked = runner.calls.select { |call| call[:step] == role }
    assert_equal refusals.size + 1, asked.length
    asked
  end

  private def assert_asked_for_assert_refused_turn_2(asked:, refusals:)
    assert_nil refusal_in(asked.first)
    refusals.each_with_index { |(_output, reason), idx| assert_match(reason, refusal_in(asked[idx + 1])) }
  end

  private def spent(run) = Giraffe::CallLedger.new(run).spent
end
