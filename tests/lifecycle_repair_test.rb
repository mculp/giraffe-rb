# frozen_string_literal: true

require_relative "support/lifecycle_play"
require_relative "../lib/giraffe/eval/lifecycle/cli"

# Both arms from an open pull request that has the ticket's mistakes in it.
class LifecycleTakeOverTest < Minitest::Test
  include LifecyclePlay

  # The script answers for free, so it may only get the first version published. The plan that the run is held to is Claude's.
  def test_giraffe_gets_the_first_version_from_a_script_and_the_rest_from_claude
    answers = with_claude("echo own; cat") do
      repair { [Understudy, FirstVersion].map { |opener| opener.open(scenario, stage: stage).then { [answerer("plan"), answerer("review")] } } }.first
    end
    assert_equal [%w[own script], %w[own own]], answers
  end

  # This Claude changes nothing, so the grade is that of the first version.
  def test_plain_claude_starts_in_the_branch_of_a_pull_request_with_the_mistakes
    asked, problems = with_claude("cat; git branch --show-current; echo '{\"type\":\"result\"}'") { repair { take_over } }
    assert_equal %w[ci acceptance description], problems
    ["This ticket has an open pull request", "\nshop-17\n"].each { |text| assert_includes asked, text }
    refute_includes asked, "a branch of your own"
  end

  # With the script as Claude too: a red check whose repair renames what the pull request adds. Claude could take the ticket
  # for a bug report, but the script's change has no test that shows a defect, so Giraffe has to skip the reproduction.
  def test_giraffe_takes_the_first_version_to_a_pull_request_a_person_can_review
    Dir.mktmpdir do |out_dir|
      assert_equal 0, Cli.call(["--rehearse", "--repair", "--unsandboxed", "--tickets", "export_row_cap", "--out-dir", out_dir], io: told = StringIO.new)
      assert_includes told.string, "export_row_cap-a-1: Ready, and said so"
      assert_includes File.read(File.join(out_dir, "trials", "export_row_cap-a-1", "run.state.jsonl")), '"skips":[{"node":"REPRODUCE"'
    end
  end

  # The workflow is compiled too, and that refuses a skip of a step that is not there or has one.
  def test_a_repair_keeps_what_the_arms_own_workflow_leaves_out
    same, other = %w[REPRODUCE DESC-SYNC].map { |node| {"node" => node, "reason" => "Not in this arm."} }
    arms = [{}, {"removed" => ["REPRODUCE"]}, {"skips" => [same]}, {"skips" => [other]}]
    assert_equal [[Understudy::SKIP], [], [same], [other, Understudy::SKIP]], arms.map { |own| skips(own) }
  end

  private

  def skips(own)
    trial = GiraffeSettings::CHECKS.merge("repo" => Dir.pwd, "store" => "local", "workflow" => Understudy.workflow(own))
    arm = Giraffe::Eval::Arm.new(name: "mine", overrides: {"workflow" => own})
    arm.validate!(trial)
    arm.settings(trial).dig("workflow", "skips").to_a
  end

  # What the block returned, and what is wrong with the pull request that it left.
  def repair
    result = nil
    problems = broken(play("export_row_cap") { result = yield })
    [result, problems]
  end

  # Who answers one of Giraffe's prompts now. Claude has to get all of it.
  def answerer(role)
    prompt = "#{File.read(File.join(StandIn::PROMPTS, "#{role}.md"))}\n#{JSON.generate('inputs' => {})}"
    answer = Giraffe::Command.new.run!([File.join(stage.bin, "claude"), "-p"], cwd: stage.repo, input: prompt)
    answer == "own\n#{prompt}" ? "own" : JSON.parse(answer).then { "script" }
  end

  # Everything that the session read and printed.
  def take_over
    arm = PlainArm.new(Giraffe::Eval::Arm.resolve("vanilla-sonnet56-high"), ask: PlainArm::TAKE_OVER)
    Repair.new(arm, opener: FirstVersion).call(scenario, stage: stage, limits: Limits.new(budget: 1.0, timeout: 9))
    File.read(arm.evidence(stage).first)
  end
end
