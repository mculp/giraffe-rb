# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "tmpdir"
require "fileutils"
require_relative "../lib/giraffe/mirror_scrub"
require_relative "../lib/giraffe/run"
require_relative "../lib/giraffe/observer"

class MirrorScrubTest < Minitest::Test
  def test_scrub_config_removes_host_absolute_paths_and_workflow_tool_argv
    scrubbed = Giraffe::MirrorScrub.state(LOCAL_RECORD)
    cfg = scrubbed.fetch("config")
    assert_host_details_are_absent(json: JSON.generate(scrubbed), cfg: cfg)
    assert_portable_config(cfg)
  end

  private def assert_portable_config(cfg)
    assert_checks_remain_portable(cfg: cfg)
    assert_supporting_commands_are_relative(cfg: cfg)
    assert_portable_tool_metadata(cfg: cfg)
  end

  LOCAL_RUBY = "/Users/alice/.local/share/mise/installs/ruby/3.4.2/bin/ruby"
  LOCAL_DIR = "/Users/alice/private/workspace"
  LOCAL_RECORD = {
    "version" => 1, "run_id" => "11111111-1111-4111-8111-111111111111", "revision" => 1,
    "config" => {
      "repo" => "#{LOCAL_DIR}/app",
      "runs_dir" => "#{LOCAL_DIR}/runs",
      "script" => "#{LOCAL_DIR}/script.json",
      "claude_bin" => "/opt/homebrew/bin/claude",
      "checks" => [[LOCAL_RUBY, "#{LOCAL_DIR}/bin/test", "--config=#{LOCAL_DIR}/cfg.yml"]],
      "lint" => [[LOCAL_RUBY, "-I#{LOCAL_DIR}/lib", "#{LOCAL_DIR}/bin/lint"]],
      "screen_checks" => [["/opt/homebrew/bin/node", "#{LOCAL_DIR}/screens.mjs", "{shots}"]],
      "spec_command" => [LOCAL_RUBY, "{spec}"],
      "proof_command" => [LOCAL_RUBY, "#{LOCAL_DIR}/proof.rb"],
      "review_app_command" => ["#{LOCAL_DIR}/deploy.sh"],
      "instructions" => ["#{LOCAL_DIR}/CLAUDE.md", "docs/guide.md"],
      "skills" => {"build" => ["#{LOCAL_DIR}/skills/build.md", "skills/local.md"]},
      "profiles" => {"instructions" => [{"path" => "#{LOCAL_DIR}/CLAUDE.md", "sha256" => "abc", "text" => "hi"}]},
      "workflow_checks" => {"Suite" => [LOCAL_RUBY, "#{LOCAL_DIR}/suite.rb"]},
      "workflow_tools" => {
        "Selector" => {
          "version" => "1.0.0",
          "argv" => [LOCAL_RUBY, "#{LOCAL_DIR}/tool.rb", "--secret-flag"],
          "role" => "selector",
          "inputs" => ["candidate"],
          "outputs" => ["tests"],
          "capabilities" => {"network" => false, "writes" => false},
          "limits" => {"timeout_seconds" => 30, "max_output_bytes" => 4096}
        }
      }
    },
    "runtime" => {}
  }.freeze

  private def assert_host_details_are_absent(json:, cfg:)
    refute_includes json, "/Users/alice"
    refute_includes json, "/opt/homebrew"
    refute_includes json, "--secret-flag"
    %w[repo runs_dir script].each { |key| refute cfg.key?(key) }
  end

  private def assert_checks_remain_portable(cfg:)
    assert_equal "claude", cfg["claude_bin"]
    assert_equal [["ruby", "test", "--config=cfg.yml"]], cfg["checks"]
    assert_equal [["ruby", "-Ilib", "lint"]], cfg["lint"]
    assert_equal [["node", "screens.mjs", "{shots}"]], cfg["screen_checks"]
    assert_equal ["ruby", "{spec}"], cfg["spec_command"]
  end

  private def assert_supporting_commands_are_relative(cfg:)
    assert_equal %w[ruby proof.rb], cfg["proof_command"]
    assert_equal ["deploy.sh"], cfg["review_app_command"]
    assert_equal %w[CLAUDE.md docs/guide.md], cfg["instructions"]
    assert_equal({"build" => %w[build.md skills/local.md]}, cfg["skills"])
    assert_equal({"Suite" => %w[ruby suite.rb]}, cfg["workflow_checks"])
  end

  private def assert_portable_tool_metadata(cfg:)
    refute cfg.dig("workflow_tools", "Selector").key?("argv")
    assert_equal "1.0.0", cfg.dig("workflow_tools", "Selector", "version")
    assert_equal ["tests"], cfg.dig("workflow_tools", "Selector", "outputs")
  end
end

class MirroredCheckpointTest < Minitest::Test
  def test_mirrored_checkpoint_and_restore_contain_no_host_paths_or_tool_argv
    Dir.mktmpdir("giraffe-scrub-e2e-") do |tmp|
      paths = prepare_repo(tmp)
      with_fake_temper(paths) { assert_mirrored_run(paths) }
    end
  end

  Paths = Data.define(:root) do
    def repo = File.join(root, "app")
    def tool_script = File.join(repo, "selector.rb")
    def guide = File.join(root, "private_guide.md")
    def temper_file = File.join(root, "temper.json")
  end

  private def prepare_repo(tmp)
    paths = Paths.new(root: tmp)
    Dir.mkdir(paths.repo)
    File.write(paths.tool_script, "puts '{}'\n")
    File.write(paths.guide, "Keep clean.\n")
    paths
  end

  private def with_fake_temper(paths)
    old_env = ENV.to_h
    start_fake_temper(paths)
    yield
  ensure
    ENV.replace(old_env)
  end

  private def start_fake_temper(paths)
    File.write(paths.temper_file, JSON.generate("context" => "+test/runs", "rows" => [], "contents" => {}, "artifacts" => [], "shapes" => {}))
    ENV.update(fake_temper_environment(paths))
  end

  private def fake_temper_environment(paths)
    {"FAKE_TEMPER_CONTEXT" => paths.temper_file, "FAKE_TEMPER_LOG" => File.join(paths.root, "temper.log"),
     "PR_GRAPH_TEMPER_BIN" => File.expand_path("../evals/fixtures/fake_temper.rb", __dir__)}
  end

  private def assert_mirrored_run(paths)
    run = Giraffe::Run.start(mirror_config(paths), ticket: {"id" => "GIR-112", "title" => "Scrub test", "description" => "Check mirroring."})
    status = run.sync
    assert status["synced"], "expected sync to succeed: #{status.inspect}"
    assert_portable_checkpoint(temper_file: paths.temper_file, tmp: paths.root, ruby_bin: RbConfig.ruby)
    assert_read_only_round_trip(tmp: paths.root, run: run)
  end



  private def mirror_config(paths)
    settings = {"store" => "mirrored", "backend" => "temper", "context" => "+test/runs",
                "repo" => paths.repo, "runs_dir" => File.join(paths.root, "runs"), "github_repo" => "example/app"}
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(settings).merge(local_commands(paths)))
  end

  private def local_commands(paths)
    quick = [RbConfig.ruby, "-e", "true"]
    {"checks" => [quick], "spec_command" => [RbConfig.ruby, "{spec}"], "instructions" => [paths.guide],
     "workflow_checks" => {"Quick" => quick}, "workflow_tools" => {"Selector" => selector_tool(paths)}}
  end

  private def selector_tool(paths)
    {"version" => "1.0.0", "argv" => [RbConfig.ruby, paths.tool_script], "role" => "selector",
     "inputs" => [], "outputs" => ["tests"], "capabilities" => {"network" => false, "writes" => false},
     "limits" => {"timeout_seconds" => 10, "max_output_bytes" => 1024}}
  end

  private def assert_portable_checkpoint(temper_file:, tmp:, ruby_bin:)
    harness_records = checkpoint_records(temper_file)
    refute_empty harness_records
    assert_no_checkout_paths(harness_records, tmp: tmp, ruby_bin: ruby_bin)
    refute harness_records.any? { |a| a.dig("content", "config", "workflow_tools", "Selector")&.key?("argv") }
  end

  private def checkpoint_records(temper_file)
    stored = JSON.parse(File.read(temper_file))
    stored.fetch("artifacts").select { |record| record.dig("content", "config").is_a?(Hash) }
  end

  private def assert_no_checkout_paths(records, tmp:, ruby_bin:)
    payload = JSON.generate(records)
    refute_includes payload, tmp, "host temp path leaked into mirrored checkpoint"
    refute_includes payload, File.dirname(ruby_bin), "host ruby dir leaked into mirrored checkpoint"
  end

  private def assert_read_only_round_trip(tmp:, run:)
    dest = File.join(tmp, "restored")
    restored_path, state = Giraffe::Run.restore(run.id, where: {context: "+test/runs"}, ticket: "GIR-112", destination: dest)
    assert_equal run.id, state["run_id"]
    assert Giraffe::Run.inspected?(restored_path)
    assert_equal run.id, Giraffe::Observer.new(File.dirname(dest)).read(run.id).dig("run", "run_id")
  end
end
