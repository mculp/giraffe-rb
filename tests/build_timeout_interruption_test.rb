# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "open3"
require_relative "../lib/giraffe/repository"
require_relative "../lib/giraffe/errors"
require_relative "../lib/giraffe/steps/build/recovery"

class BuildTimeoutInterruptionTest < Minitest::Test
  KEY = "build:1:S3"

  # Mirrors Run#checkpoint_entry over an in-memory state.
  class FakeRun
    attr_reader :state

    def initialize = @state = {"runtime" => {}}

    def checkpoint_entry(section, key:, value:)
      runtime = state.fetch("runtime")
      @state = state.merge("runtime" => runtime.merge(section => runtime.fetch(section, {}).merge(key => value)))
    end
  end

  # A model whose park note is never needed: it only yields.
  class YieldingModel
    def noting_park(_note) = yield
  end

  Services = Struct.new(:model)
  Context = Struct.new(:run, :git, :worktree, :services, :attempt, :runtime)

  def setup
    @dir = Dir.mktmpdir("build-timeout")
    @worktree = File.join(@dir, "tree")
    init_repo
    @git = Giraffe::Repository.new
    @fixture_run = FakeRun.new
  end

  def teardown = FileUtils.remove_entry(@dir)

  def test_dirty_timeout_records_an_open_timeout_interruption
    dirty_tree
    error = assert_raises(Giraffe::CommandLimit) { recovery.capture(KEY) { raise Giraffe::CommandLimit, "timed out" } }
    assert_equal "timed out", error.message
    assert_entry(BuildTimeoutInterruptionTest.log(fixture_run).open(KEY))
  end

  def test_discard_resets_the_tree_and_resolves_the_entry
    dirty_tree
    capture_timeout
    @runtime = {"build_recovery" => {"mode" => "discard", "resume" => 2}}
    assert_nil recovery.call(KEY)
    assert_discarded
  end

  def test_keep_preserves_the_edits_and_returns_the_entry
    dirty_tree
    capture_timeout
    runtime["build_recovery"] = {"mode" => "keep", "resume" => 2}
    assert_equal [KEY, "timeout"], recovery.call(KEY).values_at("unit_key", "reason")
    assert_edits_kept
  end

  def test_clean_timeout_opens_nothing
    assert_raises(Giraffe::CommandLimit) { recovery.capture(KEY) { raise Giraffe::CommandLimit, "timed out" } }
    assert_empty log.open_entries
  end

  def test_max_turns_still_records_a_max_turns_entry
    assert_raises(Giraffe::MaxTurns) { recovery.capture(KEY) { raise Giraffe::MaxTurns, "turns" } }
    assert_equal "max_turns", log.open(KEY)["reason"]
    assert_equal git.head(worktree), log.open(KEY)["head"]
  end

  private

  attr_reader :worktree, :git, :fixture_run

  def runtime = @runtime ||= {}

  def self.log(run) = Giraffe::BuildInterruptions.new(run)

  def log = self.class.log(fixture_run)

  def assert_entry(entry)
    assert_equal "timeout", entry["reason"]
    assert_equal ["tracked.txt"], entry["modified"]
    assert_equal ["new.txt"], entry["untracked"]
    assert_equal git.head(worktree), entry["head"]
    assert_equal "open", entry["status"]
  end

  def assert_discarded
    assert_equal "one\n", File.read(File.join(worktree, "tracked.txt"))
    refute File.exist?(File.join(worktree, "new.txt"))
    assert_equal "discarded", log.interruption(KEY)["action"]
    assert_nil log.open(KEY)
  end

  def assert_edits_kept
    assert_equal "two\n", File.read(File.join(worktree, "tracked.txt"))
    assert_equal "fresh\n", File.read(File.join(worktree, "new.txt"))
  end

  def capture_timeout
    assert_raises(Giraffe::CommandLimit) { recovery.capture(KEY) { raise Giraffe::CommandLimit, "timed out" } }
  end

  def recovery
    context = Context.new(fixture_run, git, worktree, Services.new(YieldingModel.new), 1, runtime)
    Giraffe::Steps::Build::Recovery.new(context)
  end

  def dirty_tree
    File.write(File.join(worktree, "tracked.txt"), "two\n")
    File.write(File.join(worktree, "new.txt"), "fresh\n")
  end

  def init_repo
    FileUtils.mkdir_p(worktree)
    File.write(File.join(worktree, "tracked.txt"), "one\n")
    commit = %w[-c user.name=t -c user.email=t@example.com commit -q -m base]
    [%w[init -q], %w[add .], commit].each { |args| run_git(*args) }
  end

  def run_git(*args)
    _out, status = Open3.capture2e("git", "-C", worktree, *args)
    raise "git #{args.first} failed" unless status.success?
  end
end
