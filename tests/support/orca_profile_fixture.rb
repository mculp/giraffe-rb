# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../../lib/giraffe/config"
require_relative "../../lib/giraffe/control"
require_relative "../../lib/giraffe/harness"
require_relative "../../lib/giraffe/runners/scripted"
require_relative "harness_doubles"
require_relative "orca_profile_replies"

# Temporary anonymized repository mirroring the Section 5 Orca profile layout for parity and BUILD tests.
module OrcaProfileFixture
  include OrcaProfileReplies

  BIN = File.expand_path("../../bin/giraffe", __dir__)
  ROLES = %w[triage investigate plan build review audit spec_audit pr_body].freeze
  FakeGitHub = HarnessDoubles::FakeGitHub

  def setup
    @tmp = File.realpath(Dir.mktmpdir("giraffe-orca-parity-"))
    @origin = init_bare_origin(File.join(tmp, "origin.git"))
    @repo = init_repo(File.join(tmp, "repo"))
    @config_path = write_orca_config
  end

  def teardown = FileUtils.remove_entry(tmp)

  private

  attr_reader :tmp, :origin, :repo, :config_path

  def init_bare_origin(path)
    FileUtils.mkdir_p(path)
    run_git(path, "init", "--bare", "-q", "-b", "main")
    path
  end

  def init_repo(path)
    FileUtils.mkdir_p(path)
    run_git(path, "init", "-q", "-b", "main")
    configure_repo(path)
    seed_repo_files(path)
    commit_and_push(path, message: "initial").then { path }
  end

  def configure_repo(path)
    run_git(path, "config", "user.name", "Test")
    run_git(path, "config", "user.email", "test@example.test")
    run_git(path, "config", "commit.gpgsign", "false")
    run_git(path, "remote", "add", "origin", origin)
  end

  def seed_repo_files(path)
    %w[bin docs skills test].each { |dir| FileUtils.mkdir_p(File.join(path, dir)) }
    write_seed_docs(path)
    write_seed_app(path)
  end

  def write_seed_docs(path)
    File.write(File.join(path, ".gitignore"), ".giraffe/\nconfig/\n")
    File.write(File.join(path, "README.md"), "INSTRUCTION_README_MARKER\n")
    File.write(File.join(path, "docs", "guide.md"), "INSTRUCTION_GUIDE_MARKER\n")
    ROLES.each { |role| File.write(File.join(path, "skills", "#{role}.md"), "SKILL_#{role.upcase}_MARKER\n") }
  end

  def write_seed_app(path)
    File.write(File.join(path, "app.rb"), "def greeting = 'old'\n")
    File.write(File.join(path, "test", "app_test.rb"), "require_relative '../app'\nabort unless greeting == 'old'\n")
    bin = File.join(path, "bin", "test")
    File.write(bin, "#!/bin/sh\nexec #{RbConfig.ruby} test/app_test.rb\n")
    File.chmod(0o755, bin)
  end

  def commit_and_push(path, message:)
    run_git(path, "add", ".")
    run_git(path, "-c", "user.name=Test", "-c", "user.email=test@example.test", "-c", "commit.gpgsign=false", "commit", "-q", "-m", message)
    run_git(path, "push", "-q", "-u", "origin", "main")
  end

  def write_orca_config(overrides = {})
    FileUtils.mkdir_p(File.join(repo, "config"))
    path = File.join(repo, "config", "orca.json")
    File.write(path, JSON.pretty_generate(orca_profile_hash.merge(overrides)))
    path
  end

  def orca_profile_hash
    orca_core_settings.merge("checks" => [["bin/test"]], "spec_command" => ["/bin/sh", "-c", "exec #{RbConfig.ruby} \"$1\"", "spec", "{spec}"],
                             "instructions" => ["../README.md", "../docs/guide.md"], "skills" => ROLES.to_h { |r| [r, ["../skills/#{r}.md"]] },
                             "workflow" => {"name" => "Demo local", "finish" => "VERIFY"}, "workflow_checks" => {"Test suite" => ["bin/test"]},
                             "workflow_models" => %w[sonnet haiku opus], "ignored_checks" => ["flaky/*"])
  end

  def orca_core_settings
    {"github_repo" => "example/app", "base" => "origin/main", "pr_base" => "main", "repo" => "..",
     "runs_dir" => "../.giraffe/orca-runs", "store" => "local", "sandbox_checks" => true, "runner" => "scripted",
     "model" => "sonnet", "models" => {"review" => "opus"}, "call_budget_usd" => 3.0, "run_budget_usd" => 25.0,
     "max_turns" => 50, "call_timeout" => 1800, "check_timeout" => 1800}
  end

  def run_git(path, *args)
    out, err, status = Open3.capture3("git", "-C", path, *args)
    raise "git failed: #{err}" unless status.success?
    out.strip
  end

  def write_gh_stub(pr_data:, threads: [])
    pr_file = File.join(tmp, "pr.json").tap { |file| File.write(file, JSON.generate(pr_data)) }
    th_file = File.join(tmp, "threads.json").tap { |file| File.write(file, JSON.generate([{"data" => {"repository" => {"pullRequest" => {"reviewThreads" => {"nodes" => threads}}}}}])) }
    path = File.join(tmp, "fake-gh")
    File.write(path, "#!/bin/sh\nif [ \"$1\" = \"pr\" ]; then cat #{pr_file}; else cat #{th_file}; fi\n")
    File.chmod(0o755, path).then { path }
  end

  def prompt_payload(runner, role:)
    call = runner.calls.find { |entry| entry[:step] == role }
    JSON.parse(call[:prompt].lines.last)
  end
end
