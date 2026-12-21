# frozen_string_literal: true

require "minitest/autorun"
require "json"
require_relative "../lib/giraffe/project/stack_pr_client"

# Verifies the default stack PR client issues retryable gh commands.
class ProjectStackRetargetTest < Minitest::Test
  class FakeRunner
    attr_reader :commands

    def initialize(output)
      @output = output
      @commands = []
    end

    def capture(*command)
      @commands << command
      @output
    end
  end

  def client(output)
    runner = FakeRunner.new(output)
    transport = PrGraph::GitHub::Transport.new(runner, sleeper: ->(_) {})
    [Giraffe::Project::StackPrClient.new(transport), runner]
  end

  def test_view_runs_gh_pr_view_and_parses_json
    stack, runner = client('{"state":"MERGED","baseRefName":"main","headRefOid":"a"}')

    assert_equal "MERGED", stack.view("example/app", 1)["state"]
    assert_equal [%w[gh pr view 1 --repo example/app --json state,baseRefName,headRefOid]], runner.commands
  end

  def test_edit_base_runs_gh_pr_edit
    stack, runner = client("")
    stack.edit_base("example/app", 2, base: "main")

    assert_equal [%w[gh pr edit 2 --repo example/app --base main]], runner.commands
  end

  def test_commands_are_retryable
    [%w[gh pr view 1], %w[gh pr edit 2]].each do |argv|
      assert PrGraph::GitHub::RetryableCommand.new(argv).retryable?
    end
  end
end
