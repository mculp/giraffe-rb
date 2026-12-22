# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "open3"
require_relative "../lib/giraffe"

module CrossCloneFixtures
  ENVS = {"GIT_AUTHOR_NAME" => "t", "GIT_COMMITTER_NAME" => "t", "GIT_AUTHOR_EMAIL" => "t@example.invalid",
          "GIT_COMMITTER_EMAIL" => "t@example.invalid", "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_SYSTEM" => "/dev/null"}.freeze

  # Real git helpers.
  module Sh
    module_function

    def git(dir, *args)
      out, err, status = Open3.capture3(ENVS, "git", *args, chdir: dir)
      raise "git #{args.join(" ")}: #{err}" unless status.success?
      out.strip
    end

    def commit(dir, text:)
      File.write(File.join(dir, "f.txt"), text)
      git(dir, "add", ".")
      git(dir, "commit", "-m", text)
      git(dir, "rev-parse", "HEAD")
    end
  end

  # A bare remote, Clone A (which delivers giraffe/run_1) and Clone B (made before the push).
  World = Struct.new(:root, :a, :b, :delivered) do
    def self.build(root)
      bare = File.join(root, "remote.git")
      Sh.git(root, "init", "--bare", "-b", "main", bare)
      a = seed(root: root, bare: bare)
      b = File.join(root, "b").tap { |dir| Sh.git(root, "clone", bare, dir) }
      new(root, a, b, deliver(a))
    end

    def self.seed(root:, bare:)
      File.join(root, "a").tap do |dir|
        Sh.git(root, "clone", bare, dir)
        Sh.commit(dir, text: "one")
        Sh.git(dir, "push", "origin", "HEAD:main")
      end
    end

    def self.deliver(dir)
      Sh.git(dir, "checkout", "-b", "giraffe/run_1")
      Sh.commit(dir, text: "two").tap { Sh.git(dir, "push", "origin", "giraffe/run_1") }
    end

    def path = File.join(root, "wt")
    def head(dir) = Sh.git(dir, "rev-parse", "HEAD")
  end

  # Records every command and can fail the first fetches transiently.
  Spy = Struct.new(:inner, :calls, :failures) do
    def run!(argv, **options)
      calls << argv
      flake! if argv.include?("fetch") && failures.positive?
      inner.run!(argv, **options)
    end

    def capture(argv, **options)
      calls << argv
      inner.capture(argv, **options)
    end

    def flake!
      self.failures -= 1
      raise Giraffe::Error, "git failed (128): Could not resolve host"
    end

    def method_missing(name, ...) = inner.public_send(name, ...)
    def respond_to_missing?(*) = true

    def fetches = calls.select { |argv| argv.include?("fetch") }
    def lookups = calls.select { |argv| argv.include?("get-url") }
  end

end

class CrossCloneWorktreeFetchTest < Minitest::Test
  include CrossCloneFixtures

  def with_world(&block) = Dir.mktmpdir("giraffe-cross-clone-") { |root| block.call(World.build(root)) }

  def spied(failures: 0, origin: nil, sleeps: [])
    Sh.git(origin, "remote", "remove", "origin") if origin
    spy = Spy.new(Giraffe::Command.new, [], failures)
    [Giraffe::Git.new(command: spy, sleeper: sleeps.method(:push)), spy]
  end

  def worktree(world, git:, base: world.delivered, fetch_ref: "giraffe/run_1")
    git.worktree(repo: world.b, path: world.path, branch: "giraffe/run_2", base: base, fetch_ref: fetch_ref)
  end

  def test_fetches_missing_base_from_origin
    with_world do |world|
      refute Open3.capture3("git", "cat-file", "-e", "#{world.delivered}^{commit}", chdir: world.b)[2].success?
      result = worktree(world, git: Giraffe::Git.new)
      assert_equal [world.delivered] * 2, [world.head(result["path"]), result["base_sha"]]
    end
  end

  def test_no_fetch_when_base_resolves_locally
    with_world do |world|
      git, spy = spied
      worktree(world, git: git, base: world.head(world.b))
      assert_equal [[], []], [spy.fetches, spy.lookups]
    end
  end

  def test_four_keyword_callers_still_work
    with_world do |world|
      result = Giraffe::Git.new.worktree(repo: world.b, path: world.path, branch: "giraffe/run_2", base: "HEAD")
      assert_equal world.head(world.b), result["base_sha"]
    end
  end

  def test_no_fetch_without_origin
    with_world do |world|
      git, spy = spied(origin: world.b)
      assert_raises(Giraffe::Error) { worktree(world, git: git) }
      assert_empty spy.fetches
    end
  end

  def test_invalid_fetch_ref_reraises_without_fetching
    ["--bad", nil, "HEAD", ""].each { |ref| assert_no_fetch_for(ref) }
  end

  def assert_no_fetch_for(ref)
    with_world do |world|
      git, spy = spied
      assert_raises(Giraffe::Error) { worktree(world, git: git, fetch_ref: ref) }
      assert_equal [[], false], [spy.fetches, File.exist?(world.path)]
    end
  end

  def test_branch_lacking_base_fetches_once_then_raises
    with_world do |world|
      git, spy = spied
      assert_raises(Giraffe::Error) { worktree(world, git: git, fetch_ref: "main") }
      assert_equal [1, false], [spy.fetches.size, File.exist?(world.path)]
    end
  end

  def test_transient_fetch_failure_is_retried
    with_world do |world|
      git, spy = spied(failures: 1, sleeps: (sleeps = []))
      head = world.head(worktree(world, git: git)["path"])
      assert_equal [2, world.delivered, [1]], [spy.fetches.size, head, sleeps]
    end
  end

  def test_resolvable_default_base_creates_worktree_without_fetch
    with_world do |world|
      git, spy = spied
      worktree(world, git: git, base: "origin/main", fetch_ref: "main")
      assert_equal [[], true], [spy.fetches, File.directory?(world.path)]
    end
  end

  def test_fetches_branch_ref_even_when_same_name_tag_exists
    with_world do |world|
      Sh.git(world.a, "tag", "giraffe/run_1", "main")
      Sh.git(world.a, "push", "origin", "refs/tags/giraffe/run_1")
      assert_equal world.delivered, world.head(worktree(world, git: Giraffe::Git.new)["path"])
    end
  end
end

# Verifies BaseResolver normalizes a single leading refs/heads/ prefix without weakening ref validation.
class CrossCloneBaseRefNormalizationTest < Minitest::Test
  include CrossCloneFixtures

  UNSAFE_REFS = ["+main", "refs/heads/+main", "refs/tags/v1", "refs/heads/refs/tags/v1",
                 "refs/remotes/origin/main", "refs/heads/refs/heads/giraffe/run_1", "refs/heads/HEAD",
                 "refs/heads/a..b", "refs/heads/a\nb", "refs/heads/", "refs/heads//main", "refs/heads/--bad"].freeze

  def test_prequalified_refs_heads_branch_is_fetched_once_without_double_qualification
    with_spy do |world, git, spy|
      result = cut(world, git: git, fetch_ref: "refs/heads/giraffe/run_1")
      assert_equal [world.delivered, [["git", "fetch", "origin", "refs/heads/giraffe/run_1"]]], [world.head(result["path"]), spy.fetches]
    end
  end

  def test_custom_non_reserved_refs_prefix_branch_is_fetched_under_refs_heads
    with_spy do |world, git, spy|
      Sh.git(world.a, "push", "origin", "#{world.delivered}:refs/heads/refs/team/run_1")
      result = cut(world, git: git, fetch_ref: "refs/team/run_1")
      assert_equal [world.delivered, [["git", "fetch", "origin", "refs/heads/refs/team/run_1"]]], [world.head(result["path"]), spy.fetches]
    end
  end

  def test_unsafe_and_double_prefixed_fetch_refs_are_rejected_without_fetching
    UNSAFE_REFS.each { |ref| assert_rejected_without_fetch(ref) }
  end

  private

  def assert_rejected_without_fetch(ref)
    with_spy do |world, git, spy|
      assert_raises(Giraffe::Error) { cut(world, git: git, fetch_ref: ref) }
      assert_equal [[], false], [spy.fetches, File.exist?(world.path)], ref
    end
  end

  def with_spy
    Dir.mktmpdir("giraffe-cross-clone-") do |root|
      spy = Spy.new(Giraffe::Command.new, [], 0)
      yield World.build(root), Giraffe::Git.new(command: spy), spy
    end
  end

  def cut(world, git:, fetch_ref:)
    git.worktree(repo: world.b, path: world.path, branch: "giraffe/run_2", base: world.delivered, fetch_ref: fetch_ref)
  end
end

# TRIAGE records the base commit before WORKTREE exists, so the harness has to fetch it there first.
class CrossCloneTriageBeforeWorktreeTest < Minitest::Test
  include CrossCloneFixtures

  TRIAGE = {"questions" => [], "summary" => "A greeting change", "ui" => false, "bug" => false, "outcome_register" => {
    "why" => "People need the greeting.", "actors" => [{"id" => "actor:user", "situation" => "A person reading a greeting."}],
    "positive_postconditions" => [{"id" => "outcome:greeting", "statement" => "People see the greeting."}],
    "negative_face" => [{"id" => "constraint:input", "statement" => "Existing input remains readable."}], "declared_gaps" => []}}.freeze

  def test_stacked_child_passes_triage_and_cuts_its_worktree_at_the_parent_commit
    Dir.mktmpdir("giraffe-cross-clone-") { |root| verify_triage_before_worktree(World.build(root)) }
  end

  private

  def verify_triage_before_worktree(world)
    record = start(world)
    error = assert_raises(Giraffe::Error) { harness(record).run }
    assert_cut_from_parent(world, run: record, error: error)
  end

  def assert_cut_from_parent(world, run:, error:)
    worktree = File.join(run.directory, "worktree")
    assert File.directory?(worktree), error.message
    assert_equal world.delivered, world.head(worktree)
    assert_equal world.delivered, triage_input_sha(run)
  end

  def triage_input_sha(run)
    run.coordinator.snapshot["artifacts"].find { |row| row["family"] == "triage_brief" }.fetch("input_sha")
  end

  # Only TRIAGE is scripted, so the run stops at the first model call after WORKTREE.
  def harness(run)
    runner = Giraffe::Runners::Scripted.new({"triage" => [TRIAGE]})
    Giraffe::Harness.new(run, runner: runner, github: Object.new, feedback: Object.new)
  end

  def start(world)
    settings = {"store" => "local", "repo" => world.b, "runs_dir" => File.join(world.root, "runs"), "github_repo" => "example/app",
                "base" => world.delivered, "pr_base" => "giraffe/run_1", "runner" => "scripted", "sandbox_checks" => false,
                "checks" => [["true"]], "spec_command" => ["true", "{spec}"]}
    ticket = {"id" => "DEMO-1", "title" => "Stacked child", "description" => "Follow up on the parent."}
    Giraffe::Run.start(Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(settings)), ticket: ticket)
  end
end
