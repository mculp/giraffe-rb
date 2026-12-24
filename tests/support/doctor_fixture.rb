# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../../lib/giraffe/doctor"

# Reusable temporary repo, config, and executable stubs for Giraffe::Doctor tests.
module DoctorFixture
  BIN = File.expand_path("../../bin/giraffe", __dir__)

  def setup
    @tmp = File.realpath(Dir.mktmpdir("giraffe-doctor-"))
    @repo = init_repo(File.join(tmp, "repo"))
    @bin_dir = File.join(tmp, "bin").tap { |dir| FileUtils.mkdir_p(dir) }
    @config_path = write_valid_config
  end

  def teardown = FileUtils.remove_entry(tmp)

  private

  attr_reader :tmp, :repo, :bin_dir, :config_path

  def init_repo(path)
    FileUtils.mkdir_p(path)
    run_git(path, "init", "-q", "-b", "main")
    configure_git_identity(path)
    run_git(path, "commit", "-q", "--allow-empty", "-m", "base")
    write_repo_files(path).then { path }
  end

  def configure_git_identity(path)
    run_git(path, "config", "user.name", "Test")
    run_git(path, "config", "user.email", "test@example.test")
    run_git(path, "config", "commit.gpgsign", "false")
    run_git(path, "config", "core.hooksPath", ".git/hooks") # hides the host's global hooksPath
  end

  def write_repo_files(path)
    FileUtils.mkdir_p(File.join(path, "bin"))
    FileUtils.mkdir_p(File.join(path, "docs"))
    File.write(File.join(path, "README.md"), "# Demo repo\n")
    File.write(File.join(path, "docs", "skill.md"), "# Build skill\n")
    make_executable(File.join(path, "bin", "test"), body: "#!/bin/sh\nexit 0\n")
  end

  def write_valid_config(overrides = {}) = write_config_as("orca.json", overrides: overrides)

  def write_config_as(name, overrides:)
    FileUtils.mkdir_p(File.join(repo, "config"))
    path = File.join(repo, "config", name)
    File.write(path, JSON.pretty_generate(base_config.merge(overrides)))
    path
  end

  def base_config
    {"github_repo" => "example/app", "base" => "main", "pr_base" => "main", "repo" => "..",
     "runs_dir" => "../.giraffe/orca-runs", "store" => "local", "sandbox_checks" => true, "runner" => "claude",
     "claude_bin" => stub_bin("claude"), "gh_bin" => stub_bin("gh"), "checks" => [["bin/test"]],
     "spec_command" => [RbConfig.ruby, "{spec}"], "instructions" => ["../README.md"],
     "skills" => {"build" => ["../docs/skill.md"]}, "workflow" => {"name" => "Demo local", "finish" => "VERIFY"}}
  end

  def stub_bin(name)
    path = File.join(bin_dir, name)
    make_executable(path, body: "#!/bin/sh\nexit 0\n")
    path
  end

  def make_executable(path, body:)
    File.write(path, body)
    File.chmod(0o755, path)
  end

  def run_git(path, *args)
    _out, err, status = Open3.capture3("git", "-C", path, *args)
    raise "git failed: #{err}" unless status.success?
  end

  def doctor(path: config_path, **options)
    Giraffe::Doctor.new(config_path: path, cwd: repo, **options).call
  end

  def check(report, id:) = report.fetch("checks").find { |row| row["id"] == id }

  def run_cli(*args, stdin: "")
    Open3.capture3(RbConfig.ruby, BIN, *args, stdin_data: stdin)
  end
end
