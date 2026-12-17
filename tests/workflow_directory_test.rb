# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require "yaml"
require_relative "../lib/giraffe/config"
require_relative "../lib/giraffe/doctor"
require_relative "../lib/giraffe/workflows/library"

module WorkflowDirectoryFixtures
  BIN = File.expand_path("../bin/giraffe", __dir__)

  def setup
    @tmp = File.realpath(Dir.mktmpdir("giraffe-wf-dir-"))
    @pack, @repo = File.join(tmp, "pack"), File.join(tmp, "repo")
    setup_pack_and_repo
  end

  def teardown = FileUtils.remove_entry(tmp)

  private

  attr_reader :tmp, :pack, :repo

  def config_path = File.join(repo, ".giraffe", "config.yml")
  def repo_wf(name) = File.join(repo, ".giraffe", "workflows", name)
  def pack_wf(name) = File.join(pack, "workflows", name)
  def load_library = Giraffe::Workflows::Library.new(Giraffe::Config.load(config_path))

  def setup_pack_and_repo
    [File.join(pack, "workflows"), File.join(repo, ".giraffe", "workflows"), File.join(repo, "bin")].each { |dir| FileUtils.mkdir_p(dir) }
    init_git(repo)
    make_executable(File.join(repo, "bin", "test"), body: "#!/bin/sh\nexit 0\n")
    write_pack_and_repo_configs
  end

  def write_pack_and_repo_configs
    claude, gh = make_executable(File.join(tmp, "claude"), body: "#!/bin/sh\nexit 0\n"), make_executable(File.join(tmp, "gh"), body: "#!/bin/sh\nexit 0\n")
    File.write(File.join(pack, "config.yml"), YAML.dump("github_repo" => "example/app", "store" => "local", "base" => "main", "pr_base" => "main",
                                                        "claude_bin" => claude, "gh_bin" => gh, "checks" => [["bin/test"]], "spec_command" => [RbConfig.ruby, "{spec}"]))
    File.write(config_path, YAML.dump("extends" => pack))
  end

  def init_git(dir)
    _o, err, status = Open3.capture3("git", "-C", dir, "init", "-q", "-b", "main")
    raise "git init failed: #{err}" unless status.success?
  end

  def make_executable(path, body:)
    File.write(path, body)
    File.chmod(0o755, path)
    path
  end

  def write_workflow(path, data:)
    File.write(path, path.end_with?(".json") ? JSON.pretty_generate(data) : YAML.dump(data))
    path
  end
end

class WorkflowDirectoryTest < Minitest::Test
  include WorkflowDirectoryFixtures

  def test_loads_yml_and_json_workflows_with_repo_override_precedence
    write_workflow(pack_wf("hotfix.yml"), data: {"name" => "Pack Hotfix", "finish" => "VERIFY"})
    write_workflow(pack_wf("pack-only.json"), data: {"name" => "Pack Only", "finish" => "PLAN"})
    write_workflow(repo_wf("hotfix.yml"), data: {"name" => "Repo Hotfix", "finish" => "PUBLISH"})
    assert_precedence_and_choices(Giraffe::Config.load(config_path))
  end

  def test_file_backed_workflows_are_read_only_and_update_revision
    wf_file = write_workflow(repo_wf("quick.yml"), data: {"name" => "Quick", "finish" => "VERIFY"})
    lib, rev1 = load_library, load_library.index["revision"]
    assert_read_only_guard(lib, rev: rev1)
    write_workflow(wf_file, data: {"name" => "Quick v2", "finish" => "VERIFY"})
    refute_equal rev1, lib.index["revision"]
  end

  def test_rejects_reserved_ids_and_invalid_yaml
    reserved = write_workflow(repo_wf("default.yml"), data: {"name" => "Bad", "finish" => "VERIFY"})
    assert_match(/Reserved workflow ID/, assert_raises(Giraffe::Workflows::Invalid) { load_library.index }.message)
    FileUtils.rm(reserved)
    File.write(repo_wf("broken.yml"), "name: [unterminated\n")
    assert_match(/Invalid workflow YAML/, assert_raises(Giraffe::Workflows::Invalid) { load_library.index }.message)
  end

  def test_rejects_symlinked_workflow_files_and_directories
    File.symlink(write_workflow(File.join(tmp, "external.yml"), data: {"name" => "Ext", "finish" => "VERIFY"}), repo_wf("linked.yml"))
    assert_match(/symlink/, assert_raises(Giraffe::Workflows::Invalid) { load_library.index }.message)
    FileUtils.rm_rf(File.join(repo, ".giraffe", "workflows"))
    File.symlink(File.join(pack, "workflows"), File.join(repo, ".giraffe", "workflows"))
    assert_match(/symlink/, assert_raises(Giraffe::Workflows::Invalid) { load_library.index }.message)
  end

  def test_doctor_reports_valid_and_broken_workflows
    write_workflow(repo_wf("good.yml"), data: {"name" => "Good", "finish" => "VERIFY"})
    assert_equal "pass", doctor_workflow_check["status"]
    write_workflow(repo_wf("bad.yml"), data: {"name" => "Bad Goal", "finish" => "NOPE"})
    wf_check = doctor_workflow_check
    assert_equal ["fail", true], [wf_check["status"], wf_check["detail"].include?("stopping point")]
  end

  def test_cli_start_dry_run_with_workflow_without_config_flag
    write_workflow(repo_wf("plan-only.yml"), data: {"name" => "Plan Only", "finish" => "PLAN"})
    ticket = File.join(tmp, "ticket.json").tap { |p| File.write(p, JSON.generate("id" => "AIE-2316", "title" => "Thin", "description" => "Test")) }
    out, err, status = Open3.capture3(RbConfig.ruby, BIN, "start", "--dry-run", "--workflow", "plan-only", "--ticket-file", ticket, chdir: repo)
    assert status.success?, "expected dry run to succeed, stderr: #{err}"
    assert_equal ["dry_run", "AIE-2316", "PLAN"], JSON.parse(out).values_at("status", "ticket", "steps").then { |s, t, steps| [s, t, steps.last] }
  end

  private

  def assert_precedence_and_choices(config)
    lib = Giraffe::Workflows::Library.new(config)
    assert_equal [["Repo Hotfix", "PUBLISH"], ["Pack Only", "PLAN"]], [lib.resolve("hotfix").values_at("name", "finish"), lib.resolve("pack-only").values_at("name", "finish")]
    assert_equal [true, true], %w[hotfix pack-only].map { |id| lib.choices.map { |row| row["id"] }.include?(id) }
    assert_equal config.workflow_dirs, config.pinned(lib.resolve("hotfix")).workflow_dirs
  end

  def assert_read_only_guard(lib, rev:)
    edit_form = lib.index["entries"].find { |entry| entry["template"]["id"] == "quick" }["template"].merge("name" => "Edited")
    assert_match(/Copy a file-backed workflow/, assert_raises(Giraffe::Workflows::Invalid) { lib.validate(edit_form) }.message)
    assert_match(/Copy a file-backed workflow/, assert_raises(Giraffe::Workflows::Invalid) { lib.save(edit_form, expected: rev) }.message)
  end

  def doctor_workflow_check
    Giraffe::Doctor.new(config_path: config_path, cwd: repo, host_os: "darwin24").call["checks"].find { |row| row["id"] == "workflows" }
  end
end
