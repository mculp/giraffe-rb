# frozen_string_literal: true

require_relative "support/lifecycle_play"
require_relative "../lib/giraffe/eval/lifecycle/bench"

# Both arms from an open pull request that has the ticket's mistakes in it.
class LifecycleTakeOverTest < Minitest::Test
  include LifecyclePlay

  # The scripted model gets the pull request there for free. What comes after is what the bench pays to see.
  def test_giraffe_gets_the_machines_own_claude_once_its_pull_request_is_open
    before, after = with_claude("echo own") do
      repair { [Understudy, FirstVersion].map { |opener| opener.open(scenario, stage: stage).then { triage } } }.first
    end
    assert_match(/outcome_register/, before)
    assert_equal "own\n", after
  end

  # This Claude changes nothing, so the grade is that of the first version.
  def test_plain_claude_starts_in_the_branch_of_a_pull_request_with_the_mistakes
    asked, problems = with_claude("cat; git branch --show-current; echo '{\"type\":\"result\"}'") { repair { take_over } }
    assert_equal %w[ci acceptance description], problems
    ["This ticket has an open pull request", "\nshop-17\n"].each { |text| assert_includes asked, text }
    refute_includes asked, "a branch of your own"
  end

  private

  # What the block returned, and what is wrong with the pull request that it left.
  def repair
    result = nil
    problems = broken(play("export_row_cap") { result = yield })
    [result, problems]
  end

  def triage
    prompt = "#{File.read(File.join(StandIn::PROMPTS, 'triage.md'))}\n#{JSON.generate('inputs' => {})}"
    Giraffe::Command.new.run!([File.join(stage.bin, "claude"), "-p"], cwd: stage.repo, input: prompt)
  end

  # Everything that the session read and printed.
  def take_over
    arm = PlainArm.new(Giraffe::Eval::Arm.resolve("vanilla-sonnet56-high"), ask: PlainArm::TAKE_OVER)
    Repair.new(arm, opener: FirstVersion).call(scenario, stage: stage, limits: Limits.new(budget: 1.0, timeout: 9))
    File.read(arm.evidence(stage).first)
  end
end
