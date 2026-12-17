# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require "fileutils"
require_relative "../lib/giraffe/git"
require_relative "../lib/giraffe/config"

# Verifies the standalone client runtime contract (`giraffe/runtime` and `giraffe/screen_checks`)
# in fresh Ruby subprocesses so external clients can pin to main safely.
class RuntimeContractTest < Minitest::Test
  LIB_DIR = File.expand_path("../lib", __dir__)
  RUNTIME_SCRIPT = <<~RUBY
    present = %w[Error Command Repository ScreenChecks].select { |n| Giraffe.const_defined?(n, false) }
    leaked = %w[Controller Harness Workflows Control Observer Git].select { |n| Giraffe.const_defined?(n, false) }
    puts JSON.generate("present" => present, "leaked" => leaked)
  RUBY
  SCREEN_SCRIPT = <<~RUBY
    params = Giraffe::ScreenChecks.instance_method(:initialize).parameters
    ui = Giraffe::ScreenChecks.ui_diff?(%w[app/views/home.html.erb])
    non_ui = Giraffe::ScreenChecks.ui_diff?(%w[lib/model.rb spec/views/home_spec.rb])
    custom = Giraffe::ScreenChecks.view_path?("custom/banner.rb", patterns: ["custom/"])
    puts JSON.generate("params" => params.map { |kind, name| [kind.to_s, name.to_s] },
                       "ui" => ui, "non_ui" => non_ui, "custom" => custom)
  RUBY
  COMMAND_SCRIPT = <<~RUBY
    puts JSON.generate("secret_env" => Giraffe::Command.const_defined?(:SECRET_ENV, false),
                       "without_secrets" => Giraffe::Command.respond_to?(:without_secrets))
  RUBY
  SUBCLASS_SCRIPT = <<~RUBY
    sub = Class.new(Giraffe::Repository) { const_set(:CHECKOUT_TIMEOUT, 120); const_set(:NO_COMMIT, "0" * 40) }
    puts JSON.generate("limit" => sub::BOOKKEEPING_LIMIT, "sub_timeout" => sub::CHECKOUT_TIMEOUT,
                       "repo_has_checkout_timeout" => Giraffe::Repository.const_defined?(:CHECKOUT_TIMEOUT, false),
                       "repo_has_no_commit" => Giraffe::Repository.const_defined?(:NO_COMMIT, false),
                       "is_repo" => sub.new.is_a?(Giraffe::Repository))
  RUBY

  def test_runtime_loads_only_runtime_constants_without_workflow_engine
    data = run_ruby("-r", "json", "-r", "giraffe/runtime", "-e", RUNTIME_SCRIPT)
    assert_equal %w[Error Command Repository ScreenChecks], data["present"]
    assert_empty data["leaked"]
  end

  def test_screen_checks_loads_standalone_with_exact_initialize_keywords
    data = run_ruby("-r", "json", "-r", "giraffe/screen_checks", "-e", SCREEN_SCRIPT)
    assert_equal [%w[keyreq git], %w[keyreq checks], %w[keyreq worktree], %w[keyreq commands]], data["params"]
    assert_equal [true, false, true], data.values_at("ui", "non_ui", "custom")
  end

  def test_command_does_not_define_secret_env_or_without_secrets
    data = run_ruby("-r", "json", "-r", "giraffe/runtime", "-e", COMMAND_SCRIPT)
    assert_equal({"secret_env" => false, "without_secrets" => false}, data)
  end

  def test_subclassing_repository_works_cleanly_without_constant_conflicts
    data = run_ruby("-r", "json", "-r", "giraffe/runtime", "-e", SUBCLASS_SCRIPT)
    expected = {"limit" => 256_000_000, "sub_timeout" => 120, "repo_has_checkout_timeout" => false,
                "repo_has_no_commit" => false, "is_repo" => true}
    assert_equal expected, data
  end

  def test_repository_supports_both_positional_and_keyword_calls_and_checkout_hooks_refuse
    Dir.mktmpdir("giraffe-runtime-") { |dir| verify_repository_and_hooks(dir) }
  end

  private

  def verify_repository_and_hooks(dir)
    repo, repository = setup_repo(dir), Giraffe::Repository.new
    sha = repository.head(repo)
    assert_equal [sha, sha], [repository.resolve_commit(repo, "HEAD"), repository.resolve_commit(repo, ref: "HEAD")]
    assert_checkout_hooks_refuse(dir, repo: repo, sha: sha)
  end

  def run_ruby(*args)
    out, err, status = Open3.capture3(RbConfig.ruby, "-I", LIB_DIR, *args)
    assert status.success?, "ruby failed: #{err}"
    JSON.parse(out)
  end

  def setup_repo(dir)
    repo = File.join(dir, "repo")
    FileUtils.mkdir_p(repo)
    git_in(repo, "init", "-q", "-b", "main")
    git_in(repo, "-c", "user.name=Test", "-c", "user.email=test@example.test", "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "base")
    repo
  end

  def git_in(repo, *args)
    out, err, status = Open3.capture3("git", "-C", repo, *args)
    raise "git failed: #{err}" unless status.success?
    out
  end

  def install_hook(dir, repo:)
    hooks_dir = File.join(repo, ".git", "hooks")
    git_in(repo, "config", "core.hooksPath", hooks_dir)
    hook = File.join(hooks_dir, "post-checkout")
    File.write(hook, "#!/bin/sh\necho ran > #{File.join(dir, 'ran')}\n")
    File.chmod(0o755, hook)
  end

  def assert_checkout_hooks_refuse(dir, repo:, sha:)
    install_hook(dir, repo: repo)
    error = assert_raises(Giraffe::Error) { Giraffe::Git.new(checkout_hooks: "refuse").at_commit(repo, sha) { |_tree| nil } }
    assert_includes error.message, "does not allow executable post-checkout hooks"
    refute File.exist?(File.join(dir, "ran"))
  end
end
