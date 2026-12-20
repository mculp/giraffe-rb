# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/init_fixture"

class InitGitignoreWarningTest < Minitest::Test
  include InitFixture

  WARN_RULES = [[".giraffe/"], [".giraffe"], ["/.giraffe/"], ["**/.giraffe"], [".giraffe/*"], ["/.giraffe/*"],
                [".giraffe/config.yml"], [".giraffe/", "!.giraffe/config.yml"],
                [".giraffe/config.yml", "# !.giraffe/config.yml"]].freeze
  QUIET_RULES = [[".giraffe/runs/"], [".giraffe/runs"], ["# .giraffe/"], [".giraffe/*", "!.giraffe/config.yml"],
                 [".giraffe/*", "!/.giraffe/config.yml"], []].freeze

  def test_warns_for_rules_that_hide_the_config_in_preview_and_write
    WARN_RULES.each do |rules|
      repo = repo_with_ignore(rules)
      assert_warns(Giraffe::Init.new(dir: repo).preview, rules)
      assert_warns(Giraffe::Init.new(dir: repo).write, rules)
    end
  end

  def test_stays_quiet_when_config_remains_committable
    QUIET_RULES.each { |rules| assert_equal [], Giraffe::Init.new(dir: repo_with_ignore(rules)).preview["warnings"], rules.inspect }
  end

  def test_missing_gitignore_yields_no_warning_and_creates_none
    repo = create_git_repo("no-ignore", branch: "main")
    assert_equal [], Giraffe::Init.new(dir: repo).write["warnings"]
    refute File.exist?(File.join(repo, ".gitignore"))
  end

  def test_gitignore_is_never_modified
    repo = repo_with_ignore([".giraffe/"])
    before = File.read(File.join(repo, ".gitignore"))
    Giraffe::Init.new(dir: repo).write
    assert_equal before, File.read(File.join(repo, ".gitignore"))
  end

  def test_root_gitignore_with_subdir_prefix_warns_for_monorepo_subdir
    sub = monorepo_subdir("svc/.giraffe/")
    assert_warns(Giraffe::Init.new(dir: sub).preview, "svc/.giraffe/")
  end

  def test_root_anchored_pattern_does_not_hide_subdir_config
    sub = monorepo_subdir("/.giraffe/")
    assert_equal [], Giraffe::Init.new(dir: sub).preview["warnings"]
  end

  private

  def monorepo_subdir(rule)
    repo = create_git_repo("mono-#{rule.hash.abs}", branch: "main")
    File.write(File.join(repo, ".gitignore"), "#{rule}\n")
    FileUtils.mkdir_p(File.join(repo, "svc")).first
  end

  def repo_with_ignore(rules)
    repo = create_git_repo("ignore-#{rules.hash.abs}", branch: "main")
    File.write(File.join(repo, ".gitignore"), rules.map { |rule| "#{rule}\n" }.join) if rules.any?
    repo
  end

  def assert_warns(result, rules)
    assert_equal 1, result["warnings"].size, rules.inspect
    assert_includes result["warnings"].first, ".giraffe/runs/"
  end
end
