# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "tmpdir"
require_relative "../lib/giraffe/config"

class ConfigYamlTest < Minitest::Test
  def setup
    @root = File.realpath(Dir.mktmpdir("giraffe-yaml-"))
    @dotdir = File.join(root, ".giraffe")
    FileUtils.mkdir_p(dotdir)
  end

  def teardown = FileUtils.remove_entry(root)

  def test_dot_giraffe_config_yml_defaults_repo_to_parent_and_runs_dir_inside_dotdir
    path = write_yaml(File.join(dotdir, "config.yml"), body: base_yaml)
    config = Giraffe::Config.load(path)
    assert_equal [root, File.join(dotdir, "runs"), "off", 1200, 20, 3],
                 [config["repo"], config["runs_dir"], config["build_sandbox"], config["max_run_seconds"], config["max_model_calls"], config["max_build_attempts"]]
  end

  def test_root_yaml_defaults_repo_to_directory_and_runs_dir_to_dot_giraffe_runs
    path = write_yaml(File.join(root, "giraffe.yaml"), body: base_yaml)
    config = Giraffe::Config.load(path)
    assert_equal [root, File.join(root, ".giraffe", "runs")], [config["repo"], config["runs_dir"]]
  end

  def test_yaml_rejects_aliases_non_mappings_and_syntax_errors
    assert_bad_yaml("base: &a origin/main\npr_base: *a\n")
    assert_bad_yaml("- not-a-mapping\n")
    assert_bad_yaml("checks: [unterminated\n")
  end

  def test_discover_finds_config_in_repo_root_subdir_and_stops_at_git
    yml = seed_discoverable_repo
    assert_equal [yml, yml], [Giraffe::Config.discover(root), Giraffe::Config.discover(File.join(root, "app", "models"))]
    child_repo = File.join(root, "subrepo").tap { |dir| FileUtils.mkdir_p(dir) }
    File.write(File.join(child_repo, ".git"), "gitdir: /tmp/worktree\n")
    assert_nil Giraffe::Config.discover(child_repo)
  end

  def test_discover_ignores_configs_outside_a_checkout
    write_yaml(File.join(dotdir, "config.yml"), body: base_yaml)
    assert_nil Giraffe::Config.discover(root)
    seed_discoverable_repo
    assert_nil Giraffe::Config.discover(File.join(root, "missing"))
  end

  def test_discover_refuses_a_config_another_user_owns
    seed_discoverable_repo
    error = assert_raises(Giraffe::Error) { Giraffe::Config::Discovery.find(root, owner: Process.euid + 1) }
    assert_match(/another user owns; pass --config/, error.message)
  end

  private

  attr_reader :root, :dotdir

  def base_yaml
    <<~YAML
      github_repo: example/app
      store: local
      checks:
        - ["bundle", "exec", "rspec"]
      spec_command: ["bundle", "exec", "rspec", "{spec}:{line}"]
      build_sandbox: "off"
      max_run_seconds: 1200
      max_model_calls: 20
      max_build_attempts: 3
    YAML
  end

  def write_yaml(path, body:)
    File.write(path, body)
    path
  end

  def seed_discoverable_repo
    FileUtils.mkdir_p(File.join(root, ".git"))
    FileUtils.mkdir_p(File.join(root, "app", "models"))
    File.write(File.join(root, "giraffe.json"), "{}")
    write_yaml(File.join(dotdir, "config.yml"), body: base_yaml)
  end

  def assert_bad_yaml(body)
    path = write_yaml(File.join(dotdir, "bad.yml"), body: body)
    assert_match(/invalid configuration YAML/, assert_raises(Giraffe::Error) { Giraffe::Config.load(path) }.message)
  end
end
