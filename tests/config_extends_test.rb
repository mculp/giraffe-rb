# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "tmpdir"
require "yaml"
require_relative "../lib/giraffe/config"

module ConfigExtendsFixtures
  def setup
    @tmp = File.realpath(Dir.mktmpdir("giraffe-extends-"))
    @repo = File.join(tmp, "repo").tap { |dir| FileUtils.mkdir_p(File.join(dir, ".giraffe")) }
    File.write(File.join(repo, "CLAUDE.md"), "# Repo guide\n")
    File.write(File.join(repo, "local_build.md"), "# Local build\n")
  end

  def teardown = FileUtils.remove_entry(tmp)

  private

  attr_reader :tmp, :repo

  def create_pack(rel_dir, config:)
    dir = File.join(tmp, rel_dir)
    %w[docs skills tools].each { |sub| FileUtils.mkdir_p(File.join(dir, sub)) }
    seed_pack_files(dir)
    write_yaml(File.join(dir, "config.yml"), data: config)
    dir
  end

  def seed_pack_files(dir)
    File.write(File.join(dir, "docs", "pack.md"), "# Pack guide\n")
    File.write(File.join(dir, "skills", "build.md"), "# Pack build\n")
    File.write(File.join(dir, "skills", "plan.md"), "# Pack plan\n")
    File.write(File.join(dir, "tools", "check.rb"), "#!/usr/bin/env ruby\nputs '{}'\n")
  end

  def base_pack_config
    base_pack_scalars.merge(base_pack_collections)
  end

  def base_pack_scalars
    {"github_repo" => "example/app", "store" => "local", "model" => "sonnet", "checks" => [["bin/pack-test"]],
     "spec_command" => ["ruby", "{spec}"], "instructions" => ["docs/pack.md"],
     "skills" => {"build" => ["skills/build.md"], "plan" => ["skills/plan.md"]}}
  end

  def base_pack_collections
    {"ignored_checks" => ["ci-flake"], "shell_writes" => ["~/.bundle"], "shell_domains" => ["rubygems.org"],
     "screen_check_paths" => ["app/views"], "workflow_models" => ["haiku"],
     "models" => {"plan" => "sonnet", "build" => "haiku"}, "check_env" => {"RAILS_ENV" => "test", "BUNDLE_JOBS" => "4"},
     "workflow_checks" => {"Lint" => ["bin/rubocop"]},
     "workflow_tools" => {"PackTool" => tool_def(["ruby", "tools/check.rb", "--strict"]), "ShellTool" => tool_def(["sh", "-c", "echo ok"])}}
  end

  def tool_def(argv)
    {"version" => "1.0", "argv" => argv, "inputs" => [], "outputs" => ["pass"],
     "capabilities" => {"network" => false, "writes" => false},
     "limits" => {"timeout_seconds" => 30, "max_output_bytes" => 10_000}}
  end

  def write_repo_config(data, name: "config.yml") = write_yaml(File.join(repo, ".giraffe", name), data: data)

  def write_yaml(path, data:)
    File.write(path, YAML.dump(data))
    path
  end
end

class ConfigExtendsMergeTest < Minitest::Test
  include ConfigExtendsFixtures

  def test_local_directory_extends_merges_scalars_lists_hashes_and_pack_paths
    pack = create_pack("base_pack", config: base_pack_config)
    config = Giraffe::Config.load(write_repo_config(child_overrides(pack)))
    assert_merged_scalars_and_lists(config, pack: pack)
    assert_merged_hashes_and_tools(config, pack: pack)
  end

  def test_parent_profile_paths_stay_anchored_to_declaring_pack_when_missing_or_shadowed
    assert_missing_profile({"instructions" => ["docs/absent.md"]}, path: "docs/absent.md")
    assert_missing_profile({"skills" => {"build" => ["skills/absent.md"]}}, path: "skills/absent.md")
  end

  def test_pack_tool_keeps_its_role_and_never_reaches_outside_the_pack
    File.write(File.join(tmp, "outside.rb"), "puts 1\n")
    pack = create_pack("base_pack", config: base_pack_config.merge("workflow_tools" => {"Pick" => tool_def(["ruby", "../outside.rb"]).merge("role" => "selector")}))
    tool = Giraffe::Config.load(write_repo_config({"extends" => pack}))["workflow_tools"]["Pick"]
    assert_equal ["selector", ["ruby", "../outside.rb"]], tool.values_at("role", "argv")
  end

  def test_repo_identity_and_commands_come_from_the_child_repository_and_pack
    pack = create_pack("base_pack", config: base_pack_config.except("github_repo"))
    config = Giraffe::Config.load(write_repo_config({"extends" => pack}))
    assert_equal [repo, File.join(repo, ".giraffe", "runs"), [["bin/pack-test"]]], config.data.values_at("repo", "runs_dir", "checks")
  end

  def test_multi_level_and_array_extends_apply_base_to_leaf_order
    left, right = build_diamond_layers
    cfg = write_repo_config({"extends" => [left, right], "ignored_checks" => %w[l1 c1]})
    config = Giraffe::Config.load(cfg)
    assert_equal ["opus", [["left"]], %w[g1 l1 r1 c1]], [config["model"], config["checks"], config["ignored_checks"]]
  end

  private

  def assert_missing_profile(profile, path:)
    pack = create_pack("base_pack", config: base_pack_config.merge(profile))
    child_path = File.join(repo, ".giraffe", path)
    FileUtils.mkdir_p(File.dirname(child_path))
    File.write(child_path, "# Child\n")
    assert_includes assert_raises(Errno::ENOENT) { Giraffe::Config.load(write_repo_config(profile.merge("extends" => pack))) }.message, File.join(pack, path)
  end

  def child_overrides(pack)
    {"extends" => pack, "model" => "opus", "checks" => [["bin/custom-test"]], "instructions" => ["../CLAUDE.md"],
     "skills" => {"build" => ["../local_build.md"], "verify" => ["../local_build.md"]}, "ignored_checks" => ["lint-extra"],
     "shell_writes" => ["~/.npm"], "shell_domains" => ["api.example.com"], "screen_check_paths" => ["app/components"],
     "workflow_models" => ["opus"], "models" => {"build" => "opus"}, "check_env" => {"RAILS_ENV" => "ci", "EXTRA" => "1"},
     "workflow_checks" => {"Spec" => ["bin/rspec"]}, "workflow_tools" => {"LocalTool" => tool_def(["bin/local-tool"])}}
  end

  def assert_merged_scalars_and_lists(config, pack:)
    assert_equal [nil, "opus", [["bin/custom-test"]], [File.join(pack, "docs", "pack.md"), "../CLAUDE.md"]],
                 [config["extends"], config["model"], config["checks"], config["instructions"]]
    assert_equal({"build" => [File.join(pack, "skills", "build.md"), "../local_build.md"], "plan" => [File.join(pack, "skills", "plan.md")], "verify" => ["../local_build.md"]}, config["skills"])
    assert_equal [%w[ci-flake lint-extra], %w[~/.bundle ~/.npm], %w[rubygems.org api.example.com], %w[app/views app/components], %w[haiku opus]],
                 config.data.values_at("ignored_checks", "shell_writes", "shell_domains", "screen_check_paths", "workflow_models")
  end

  def assert_merged_hashes_and_tools(config, pack:)
    assert_equal({"plan" => "sonnet", "build" => "opus"}, config["models"])
    assert_equal({"RAILS_ENV" => "ci", "BUNDLE_JOBS" => "4", "EXTRA" => "1"}, config["check_env"])
    assert_equal({"Lint" => ["bin/rubocop"], "Spec" => ["bin/rspec"]}, config["workflow_checks"])
    assert_equal [["ruby", File.join(pack, "tools", "check.rb"), "--strict"], ["sh", "-c", "echo ok"], ["bin/local-tool"]],
                 %w[PackTool ShellTool LocalTool].map { |name| config["workflow_tools"][name]["argv"] }
  end

  def build_diamond_layers
    grand = write_yaml(File.join(tmp, "grand.yml"), data: {"github_repo" => "example/app", "store" => "local", "spec_command" => ["ruby", "{spec}"],
                                                           "checks" => [["grand"]], "model" => "haiku", "ignored_checks" => ["g1"]})
    left = write_yaml(File.join(tmp, "left.yml"), data: {"extends" => grand, "model" => "sonnet", "checks" => [["left"]], "ignored_checks" => ["l1"]})
    [left, write_yaml(File.join(tmp, "right.yml"), data: {"model" => "opus", "ignored_checks" => ["r1"]})]
  end
end

class ConfigExtendsResolutionTest < Minitest::Test
  include ConfigExtendsFixtures

  def test_pack_ref_resolves_via_env_and_errors_when_missing
    dir_style, at_style = create_pack("packs/example/demo/v1", config: base_pack_config), create_pack("packs/example/alt@v2", config: base_pack_config.merge("model" => "opus"))
    with_pack_path(File.join(tmp, "packs")) { assert_pack_refs(dir_style: dir_style, at_style: at_style) }
  end

  def test_cycle_detection_and_depth_limit
    a, b = File.join(tmp, "a.yml"), File.join(tmp, "b.yml")
    write_yaml(a, data: {"extends" => b})
    write_yaml(b, data: {"extends" => a})
    assert_match(/circular extends/, assert_raises(Giraffe::Error) { Giraffe::Config.load(a) }.message)
    assert_match(/depth exceeds maximum of 8/, assert_raises(Giraffe::Error) { Giraffe::Config.load(build_chain(10)) }.message)
  end

  def test_unknown_keys_fail_fast_in_pack_and_child
    bad_pack = create_pack("bad_pack", config: base_pack_config.merge("pack_typo" => true))
    assert_match(/pack_typo/, assert_raises(Giraffe::Error) { Giraffe::Config.load(write_repo_config({"extends" => bad_pack})) }.message)
    good_pack = create_pack("good_pack", config: base_pack_config)
    cfg_bad = write_repo_config({"extends" => good_pack, "child_typo" => 1}, name: "bad_child.yml")
    assert_match(/child_typo/, assert_raises(Giraffe::Error) { Giraffe::Config.load(cfg_bad) }.message)
  end

  private

  def assert_pack_refs(dir_style:, at_style:)
    cfg_dir = Giraffe::Config.load(write_repo_config({"extends" => "example/demo@v1"}))
    cfg_at = Giraffe::Config.load(write_repo_config({"extends" => "example/alt@v2"}, name: "alt.yml"))
    assert_equal [[File.join(dir_style, "docs", "pack.md")], "opus", [File.join(at_style, "docs", "pack.md")]], [cfg_dir["instructions"], cfg_at["model"], cfg_at["instructions"]]
    error = assert_raises(Giraffe::Error) { Giraffe::Config.load(write_repo_config({"extends" => "example/missing@v9"}, name: "missing.yml")) }
    assert_includes error.message, File.join(tmp, "packs", "example", "missing", "v9")
  end

  def build_chain(count)
    paths = (0...count).map { |i| File.join(tmp, "chain_#{i}.yml") }
    write_yaml(paths.last, data: base_pack_config.slice("github_repo", "store", "checks", "spec_command"))
    (count - 2).downto(0) { |i| write_yaml(paths[i], data: {"extends" => paths[i + 1]}) }
    paths.first
  end

  def with_pack_path(value)
    previous = ENV["GIRAFFE_PACK_PATH"]
    ENV["GIRAFFE_PACK_PATH"] = value
    yield
  ensure
    previous.nil? ? ENV.delete("GIRAFFE_PACK_PATH") : ENV["GIRAFFE_PACK_PATH"] = previous
  end
end
