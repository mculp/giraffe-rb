# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "timeout"
require "tmpdir"
require_relative "../lib/giraffe/git"
require_relative "../lib/giraffe/mutation_runner"
require_relative "../lib/giraffe/steps/verify/failure_identity"
require_relative "../lib/giraffe/steps/verify/mutation_proofs"
require_relative "../lib/giraffe/steps/verify/spec_command"
require_relative "../lib/giraffe/worktree/hydrator"
require_relative "support/core_git_repository"

# Proof checkouts made at the same time in one real repository.
class ParallelProofCheckoutsTest < Minitest::Test
  include CoreGitRepository

  def test_checkouts_made_together_are_separate_and_leave_nothing_behind
    everyone_in = Queue.new
    trees = in_threads(6) { git.at_commit(repo, sha: head) { |tree| meet(everyone_in, count: 6) && inspect_tree(tree) } }
    assert_equal 6, trees.uniq.length
    assert_equal 6, trees.map { |tree| File.basename(tree) }.uniq.length, "git files each worktree under its last path component"
    assert_nothing_left
  end

  # Returns only once every thread is inside its own checkout, which checkouts made in turn would never manage.
  private def meet(arrivals, count:)
    arrivals << 1
    Timeout.timeout(20) { sleep 0.005 until arrivals.size == count }
    true
  end

  private def inspect_tree(tree)
    assert_equal "puts 'base'\n", File.read(File.join(tree, "app.rb"))
    File.write(File.join(tree, "app.rb"), tree)
    sleep 0.01
    assert_equal tree, File.read(File.join(tree, "app.rb"))
    tree
  end

  def test_a_block_that_raises_disturbs_no_other_checkout
    outcomes = in_threads(6) { |index| outcome_of(index) }
    assert_equal [:ok, "boom-1", :ok, "boom-3", :ok, "boom-5"], outcomes
    assert_nothing_left
  end

  private def outcome_of(index)
    git.at_commit(repo, sha: head) { index.odd? ? raise("boom-#{index}") : :ok }
  rescue RuntimeError => error
    error.message
  end

  def test_a_cancelled_run_still_takes_its_checkout_away
    cancelled = false
    git = Giraffe::Git.new(command: Giraffe::Command.new(cancelled: -> { cancelled }))
    assert_raises(Giraffe::Cancelled) { git.at_commit(repo, sha: head) { |tree| cancelled = true and git.head(tree) } }
    assert_nothing_left
  end

  def test_a_failed_proof_stops_its_siblings_and_their_checkouts_go_too
    inside, commit = Queue.new, head
    assert_raises(Giraffe::InvalidOutput) do
      Giraffe::OrderedPool.map([0, 1, 2, 3], limit: 4) { |item| git.at_commit(repo, sha: commit) { |tree| fail_or_linger(item, tree: tree, inside: inside) } }
    end
    assert_nothing_left
  end

  private def fail_or_linger(item, tree:, inside:)
    inside << 1
    return Giraffe::Command.new.capture(%w[sleep 30], cwd: tree) unless item.zero?
    Timeout.timeout(20) { sleep 0.005 until inside.size == 4 }
    raise Giraffe::InvalidOutput
  end

  # Linked dependencies need an entry in an exclude file that every worktree of the repository shares.
  def test_checkouts_hydrated_together_add_one_exclude_entry
    commit = commit_ignored_dependencies
    git = Giraffe::Git.new(on_proof_checkout: ->(tree, git:) { linking_hydrator(tree, git: git).hydrate_dependencies })
    linked = in_threads(6) { git.at_commit(repo, sha: commit) { |tree| File.read(File.join(tree, "node_modules/dep.js")) } }
    assert_equal ["dep"] * 6, linked
    assert_equal 1, File.readlines(File.join(repo, ".git/info/exclude"), chomp: true).count("/node_modules")
  end

  private def commit_ignored_dependencies
    write(".gitignore", content: "node_modules/\n")
    write("node_modules/dep.js", content: "dep")
    commit_all("ignore dependencies")
  end

  private def linking_hydrator(tree, git:)
    Giraffe::Worktree::Hydrator.new(config: {"repo" => repo, "git_root" => repo}, git: git, worktree: tree, options: {host_os: "linux"})
  end

  private

  def in_threads(count, &work) = Array.new(count) { |index| Thread.new(index, &work) }.map(&:value)

  def assert_nothing_left
    assert_equal [repo], registered_worktrees
    assert_empty Dir.children(scratch)
    refute Dir.exist?(File.join(repo, ".git/worktrees"))
  end
end

# One runner proving mutations from several threads.
class ParallelMutationRunnerTest < Minitest::Test
  include CoreGitRepository

  # Exits as the source says it should, and keeps what it was asked to run.
  class SourceChecks
    attr_reader :runs

    def initialize(unmutated: 0) = (@unmutated, @runs = unmutated, Queue.new)

    def run(tree, commands:)
      source = File.read(File.join(tree, "app.rb"))
      runs << [commands.first, source]
      sleep 0.02
      [{"exit_code" => source.include?("base") ? unmutated : 1, "excerpt" => "ran"}]
    end

    def baselines = Array.new(runs.size) { runs.pop }.select { |_command, source| source.include?("base") }.map(&:first)

    private

    attr_reader :unmutated
  end

  def test_proofs_sharing_a_command_run_it_unmutated_once
    checks = SourceChecks.new
    runner = runner(checks)
    results = in_threads(8) { |index| runner.prove(patch("puts #{index}"), command: ["spec-#{index % 2}"]).fetch("result") }
    assert_equal ["fail"] * 8, results
    assert_equal %w[spec-0 spec-1], checks.baselines.flatten.sort
  end

  def test_a_failing_baseline_runs_once_and_reaches_every_proof
    checks = SourceChecks.new(unmutated: 1)
    runner = runner(checks)
    messages = in_threads(8) { |index| assert_raises(Giraffe::BaselineFailed) { runner.prove(patch("puts #{index}"), command: ["spec"]) }.message }
    assert_equal 1, messages.uniq.length
    assert_equal [["spec"]], checks.baselines
  end

  # VERIFY stops asking for repairs once one failure keeps coming back, so where it was seen must not make it a new one.
  def test_a_failure_that_names_its_checkout_is_the_same_failure_in_the_next_one
    trees = Array.new(2) { git.at_commit(repo, sha: head) { |tree| tree } } << "/tmp/giraffe-proof-1/tree"
    assert_equal 1, trees.map { |tree| failure_id("#{tree}/app.rb:3") }.uniq.length
    refute_equal failure_id("#{trees.first}/app.rb:3"), failure_id("#{trees.first}/other.rb:3")
  end

  private def failure_id(place)
    Giraffe::Steps::Verify::FailureIdentity.for("reason" => "spec fails from a clean checkout with no mutation applied (exit 1): #{place}: boom")
  end

  def test_tracked_files_are_listed_once
    command = RecordingCommand.new
    runner = runner(SourceChecks.new, git: Giraffe::Git.new(command: command))
    3.times { |index| runner.prove(patch("puts #{index}"), command: ["spec"]) }
    assert_equal 1, command.calls.count { |argv, _options| argv == %w[git ls-files -z] }
  end

  private

  def runner(checks, git: self.git)
    Giraffe::MutationRunner.new(git: git, checks: checks, target: Giraffe::MutationRunner::Target.new(worktree: repo, candidate: head))
  end

  def patch(line) = "diff --git a/app.rb b/app.rb\n--- a/app.rb\n+++ b/app.rb\n@@ -1 +1 @@\n-puts 'base'\n+#{line}\n"
  def in_threads(count, &work) = Array.new(count) { |index| Thread.new(index, &work) }.map(&:value)
end

# The order a spec audit's proofs run, finish and fail in.
class ParallelMutationProofsTest < Minitest::Test
  # Each step does what the test gave it, and is written down as it starts.
  class ScriptedRunner
    attr_reader :log

    def initialize(refuse: {}, baseline: {}, prove: {}) = (@steps, @log = {refuse: refuse, baseline: baseline, prove: prove}, Queue.new)

    def refuse_new_files!(patch) = perform(:refuse, key: patch)
    def baseline(command) = perform(:baseline, key: command.first)
    def prove(patch, command:) = {"result" => "fail", "command" => command, "value" => perform(:prove, key: patch)}
    def logged(kind) = Array.new(log.size) { log.pop }.select { |row| row.first == kind }.map(&:last).sort

    private

    attr_reader :steps

    def perform(kind, key:)
      log << [kind, key]
      steps.fetch(kind).fetch(key) { -> {} }.call
    end
  end

  def setup
    @root = File.realpath(Dir.mktmpdir("giraffe-parallel-proofs-"))
    File.write(File.join(root, "a_test.rb"), "line\n" * 20)
  end

  def teardown = FileUtils.remove_entry(root)

  def test_proofs_overlap
    arrivals = Queue.new
    meet = -> { arrivals << 1; Timeout.timeout(20) { sleep 0.005 until arrivals.size == 4 } }
    assert_equal 4, prove(4, runner: ScriptedRunner.new(prove: patches(4).to_h { |patch| [patch, meet] })).length
  end

  def test_four_proofs_take_about_as_long_as_one
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    prove(4, runner: ScriptedRunner.new(prove: patches(4).to_h { |patch| [patch, -> { sleep 0.15 }] }))
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 0.35
  end

  def test_proofs_come_back_in_the_specs_order_whichever_finishes_first
    slow_first = patches(4).each_with_index.to_h { |patch, index| [patch, -> { sleep(0.08 - (index * 0.02)); index }] }
    proofs = prove(4, runner: ScriptedRunner.new(prove: slow_first))
    assert_equal [0, 1, 2, 3], proofs.map { |proof| proof["value"] }
    assert_equal specs(4).map { |spec| spec["ref"] }, proofs.map { |proof| proof["ref"] }
  end

  def test_a_bad_citation_is_refused_before_anything_runs
    runner = ScriptedRunner.new
    bad = [spec(1), spec(99), spec(98)]
    error = assert_raises(Giraffe::InvalidOutput) { proofs(runner).call(bad) }
    assert_match(/a_test\.rb:99\z/, error.message)
    assert_empty runner.log
  end

  def test_a_patch_that_cannot_be_read_is_refused_before_anything_runs
    runner = ScriptedRunner.new(refuse: {"patch-2" => -> { raise Giraffe::PatchRejected, "corrupt patch" }})
    error = assert_raises(Giraffe::PatchRejected) { prove(3, runner: runner) }
    assert_match(/patch for a_test\.rb:2 does not apply/, error.message)
    assert_empty runner.logged(:baseline)
  end

  def test_no_mutation_runs_when_a_spec_fails_without_one
    failing = %w[1 3].to_h { |line| [line, -> { raise Giraffe::BaselineFailed, "spec #{line}" }] }
    failing["1"] = -> { sleep 0.05; raise Giraffe::BaselineFailed, "spec 1" }
    runner = ScriptedRunner.new(baseline: failing)
    assert_equal "spec 1", assert_raises(Giraffe::BaselineFailed) { prove(4, runner: runner) }.message
    assert_empty runner.logged(:prove)
  end

  def test_a_command_several_specs_share_is_warmed_once
    runner = ScriptedRunner.new
    proofs(runner).call([spec(1), spec(1), spec(2)])
    assert_equal %w[1 2], runner.logged(:baseline)
  end

  def test_the_earliest_failing_spec_is_the_one_reported
    failing = {"patch-1" => -> { sleep 0.05; raise Giraffe::PatchRejected, "first" }, "patch-3" => -> { raise Giraffe::InvalidOutput, "third" }}
    5.times do
      error = assert_raises(Giraffe::PatchRejected) { prove(4, runner: ScriptedRunner.new(prove: failing)) }
      assert_equal "The mutation patch for a_test.rb:1 does not apply: first. Check the paths and context against the candidate.", error.message
    end
  end

  def test_specs_still_waiting_do_not_start_after_a_failure
    second = Queue.new
    held = -> { second << :started; sleep 0.005 until Giraffe::Command.stopped? }
    runner = ScriptedRunner.new(prove: {"patch-1" => -> { second.pop; raise Giraffe::InvalidOutput, "first" }, "patch-2" => held})
    assert_raises(Giraffe::InvalidOutput) { prove(10, runner: runner, concurrency: 2) }
    assert_equal %w[patch-1 patch-2], runner.logged(:prove)
  end

  def test_one_at_a_time_when_asked
    threads = Queue.new
    note = -> { threads << Thread.current }
    prove(3, runner: ScriptedRunner.new(prove: patches(3).to_h { |patch| [patch, note] }), concurrency: 1)
    assert_equal [Thread.current] * 3, Array.new(3) { threads.pop }
  end

  private

  attr_reader :root

  def prove(count, runner:, **options) = proofs(runner, **options).call(specs(count))

  def proofs(runner, **options)
    command = Giraffe::Steps::Verify::SpecCommand.new(["{line}"])
    Giraffe::Steps::Verify::MutationProofs.new(runner: runner, worktree: root, paths: ["a_test.rb"], spec_command: command, **options)
  end

  def specs(count) = (1..count).map { |line| spec(line) }
  def spec(line) = {"ref" => "a_test.rb:#{line}", "patch" => "patch-#{line}"}
  def patches(count) = specs(count).map { |spec| spec["patch"] }
end
