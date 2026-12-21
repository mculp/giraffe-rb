# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/branch_prefix_helpers"
require_relative "support/project_presets_helpers"

# Verifies branch_prefix configuration: defaults, normalization, and strict validation.
class BranchPrefixConfigTest < Minitest::Test
  include BranchPrefixHelpers

  BAD_TEXT = ["", "   ", "-bad", "/abs", "a/../b", "bad..ref", "has space", "foo.lock", "a//b", "x@{y", "a/.", "a\u0001b"].freeze

  def test_default_config_yields_giraffe_prefix
    assert_equal "giraffe/", Giraffe::Config::DEFAULTS["branch_prefix"]
    assert_equal "giraffe/", build_config["branch_prefix"]
  end

  def test_prefixes_normalize_to_one_trailing_slash_and_stay_stable
    {"custom" => "custom/", "custom/" => "custom/", "team/giraffe" => "team/giraffe/"}.each do |given, expected|
      once = build_config("branch_prefix" => given)["branch_prefix"]
      assert_equal [expected, expected], [once, build_config("branch_prefix" => once)["branch_prefix"]]
    end
  end

  def test_bad_text_prefixes_are_refused_naming_branch_prefix
    BAD_TEXT.each do |value|
      error = assert_raises(Giraffe::Error, value.inspect) { build_config("branch_prefix" => value) }
      assert_match(/\Abranch_prefix must /, error.message, value.inspect)
    end
  end

  def test_non_string_prefixes_are_refused_as_text
    [nil, 5, ["a"]].each do |value|
      error = assert_raises(Giraffe::Error, value.inspect) { build_config("branch_prefix" => value) }
      assert_equal "branch_prefix must be text", error.message
    end
  end
end

# Verifies the Worktree step names the branch from branch_prefix or a valid ticket branchName, in a real repo.
class BranchPrefixWorktreeTest < Minitest::Test
  include BranchPrefixHelpers

  def test_default_and_configured_prefixes_name_the_branch
    assert_equal "giraffe/RUN", worktree_branch({}, ticket: {})
    assert_equal "custom/RUN", worktree_branch({"branch_prefix" => "custom"}, ticket: {})
    assert_equal "team/giraffe/RUN", worktree_branch({"branch_prefix" => "team/giraffe/"}, ticket: {})
  end

  def test_valid_ticket_branch_name_is_used_exactly
    assert_equal "feat/DOG-2-thing", worktree_branch({"branch_prefix" => "custom"}, ticket: {"branchName" => "feat/DOG-2-thing"})
  end

  def test_unusable_ticket_branch_names_fall_back_to_the_prefix_name
    refute Giraffe::BranchName.valid_name?("HEAD")
    ["", "-x", "/x", "a..b", "a b", "HEAD"].each do |bad|
      assert_equal "custom/RUN", worktree_branch({"branch_prefix" => "custom"}, ticket: {"branchName" => bad}), bad.inspect
    end
  end
end

# Verifies runs pinned before branch_prefix existed, stack PR bases, the execution digest, and Adopt PR.
class BranchPrefixCompatibilityTest < Minitest::Test
  include BranchPrefixHelpers

  def test_pinned_config_without_branch_prefix_resolves_to_default
    run = RunDouble.new("run-1", build_config, {})
    assert_equal "giraffe/run-1", Giraffe::BranchName.for_run(run.id, prefix: run.config["branch_prefix"])
  end

  def test_stack_pr_base_accepts_new_and_legacy_sibling_branches_but_not_others
    config = build_config("branch_prefix" => "custom")
    accepted = %w[custom/child-1 codex/giraffe-child-1 main custom/other].select { |base| sibling?(base, config: config) }
    assert_equal %w[custom/child-1 codex/giraffe-child-1], accepted
  end

  def test_stack_pr_base_defaults_to_giraffe_prefix
    assert sibling?("giraffe/child-1")
  end

  def test_execution_digest_ignores_branch_prefix
    digests = %w[giraffe/ custom/].map { |prefix| Giraffe::Workflows::Contract.execution(build_config("branch_prefix" => prefix)) }
    assert_equal 1, digests.uniq.size
  end

  def test_adopted_pr_keeps_its_own_branch
    pull_request = Giraffe::Control::PullRequest.new(build_config("branch_prefix" => "custom"), command: gh_double)
    _ticket, meta = pull_request.resolve("number" => 42, "repository" => "example/app")
    assert_equal "feat/adopt", meta["head_ref"]
  end

  private

  def sibling?(base, config: build_config) = Giraffe::Control::StackPrBase.sibling_base?(config, base: base, child_run_id: "child-1")

  def pr_view
    {"number" => 42, "state" => "OPEN", "url" => "https://github.com/example/app/pull/42", "title" => "Fix", "body" => "b",
     "baseRefOid" => git("rev-parse", "HEAD").strip, "headRefOid" => "a" * 40, "baseRefName" => "main", "headRefName" => "feat/adopt",
     "isCrossRepository" => false, "headRepository" => {"name" => "app"}, "headRepositoryOwner" => {"login" => "example"},
     "comments" => [], "reviews" => []}
  end

  def gh_double
    threads = [{"data" => {"repository" => {"pullRequest" => {"reviewThreads" => {"nodes" => []}}}}}]
    Struct.new(:view, :threads) do
      def run!(argv, **) = JSON.generate(argv[1] == "pr" ? view : threads)
      def capture(_argv, **) = {"status" => 0, "stdout" => "", "stderr" => ""}
    end.new(pr_view, threads)
  end
end

# Verifies Project Stack children are branched, based, and looked up under the configured prefix.
class BranchPrefixStackTest < Minitest::Test
  include ProjectPresetsHelpers

  def test_stack_children_use_the_configured_prefix_for_bases_and_delivered_commits
    _config, project = start_project("giraffe-project-stack")
    first = spawned.first.last
    head = deliver_branch!(child_run(first), prefix: "custom/")
    Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick
    assert_equal [head, "custom/#{first}"], spawned.last.values_at(2, 3)
  end

  private

  def extra_base = {"branch_prefix" => "custom/"}
end
