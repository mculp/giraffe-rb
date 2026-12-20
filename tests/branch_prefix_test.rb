# frozen_string_literal: true

require "minitest/autorun"
require "ostruct"
require_relative "../lib/giraffe"
require_relative "../lib/giraffe/steps/worktree"

class BranchPrefixWorktreeStepTest < Minitest::Test
  Git = Struct.new(:branch) do
    def worktree(repo:, path:, branch:, base:)
      self.branch = branch
      {"branch" => branch, "base_sha" => "abc"}
    end
  end

  def test_default_prefix_names_the_branch
    assert_equal "giraffe/run-1", branch_for({}, {})
  end

  def test_custom_prefix_with_and_without_slash
    assert_equal "custom/run-1", branch_for({"branch_prefix" => "custom"}, {})
    assert_equal "custom/run-1", branch_for({"branch_prefix" => "custom/"}, {})
  end

  def test_valid_ticket_branch_name_wins
    assert_equal "feat/DOG-2", branch_for({"branch_prefix" => "custom/"}, {"branchName" => "feat/DOG-2"})
  end

  def test_unusable_ticket_branch_names_fall_back_silently
    ["", " ", "-x", "/x", "a..b", "a b", nil, 5].each do |bad|
      assert_equal "custom/run-1", branch_for({"branch_prefix" => "custom/"}, {"branchName" => bad}), bad.inspect
    end
  end

  private

  def branch_for(config, ticket)
    git = Git.new
    run = OpenStruct.new(id: "run-1", config: {"base" => "main", "repo" => Dir.pwd}.merge(config), state: {"ticket" => ticket})
    context = OpenStruct.new(run: run, git: git, worktree: "/nonexistent")
    Giraffe::Steps::Worktree.new.send(:create_worktree, context)
    git.branch
  end
end
