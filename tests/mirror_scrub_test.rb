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
    host = "/Users/alice/.local/share/mise/installs/ruby/3.4.2/bin/ruby"
    secret_dir = "/Users/alice/private/workspace"
    record = {
      "version" => 1, "run_id" => "11111111-1111-4111-8111-111111111111", "revision" => 1,
      "config" => {
        "repo" => "#{secret_dir}/app",
        "runs_dir" => "#{secret_dir}/runs",
        "script" => "#{secret_dir}/script.json",
        "claude_bin" => "/opt/homebrew/bin/claude",
        "checks" => [[host, "#{secret_dir}/bin/test", "--config=#{secret_dir}/cfg.yml"]],
        "lint" => [[host, "-I#{secret_dir}/lib", "#{secret_dir}/bin/lint"]],
        "screen_checks" => [["/opt/homebrew/bin/node", "#{secret_dir}/screens.mjs", "{shots}"]],
        "spec_command" => [host, "{spec}"],
        "proof_command" => [host, "#{secret_dir}/proof.rb"],
        "review_app_command" => ["#{secret_dir}/deploy.sh"],
        "instructions" => ["#{secret_dir}/CLAUDE.md", "docs/guide.md"],
        "skills" => {"build" => ["#{secret_dir}/skills/build.md", "skills/local.md"]},
        "profiles" => {"instructions" => [{"path" => "#{secret_dir}/CLAUDE.md", "sha256" => "abc", "text" => "hi"}]},
        "workflow_checks" => {"Suite" => [host, "#{secret_dir}/suite.rb"]},
        "workflow_tools" => {
          "Selector" => {
            "version" => "1.0.0",
            "argv" => [host, "#{secret_dir}/tool.rb", "--secret-flag"],
            "role" => "selector",
            "inputs" => ["candidate"],
            "outputs" => ["tests"],
            "capabilities" => {"network" => false, "writes" => false},
            "limits" => {"timeout_seconds" => 30, "max_output_bytes" => 4096}
          }
        }
      },
      "runtime" => {}
    }

    scrubbed = Giraffe::MirrorScrub.state(record)
    cfg = scrubbed.fetch("config")
    json = JSON.generate(scrubbed)

    refute_includes json, "/Users/alice"
    refute_includes json, "/opt/homebrew"
    refute_includes json, "--secret-flag"
    refute cfg.key?("repo")
    refute cfg.key?("runs_dir")
    refute cfg.key?("script")
    assert_equal "claude", cfg["claude_bin"]
    assert_equal [["ruby", "test", "--config=cfg.yml"]], cfg["checks"]
    assert_equal [["ruby", "-Ilib", "lint"]], cfg["lint"]
    assert_equal [["node", "screens.mjs", "{shots}"]], cfg["screen_checks"]
    assert_equal ["ruby", "{spec}"], cfg["spec_command"]
    assert_equal %w[ruby proof.rb], cfg["proof_command"]
    assert_equal ["deploy.sh"], cfg["review_app_command"]
    assert_equal %w[CLAUDE.md docs/guide.md], cfg["instructions"]
    assert_equal({"build" => %w[build.md skills/local.md]}, cfg["skills"])
    assert_equal({"Suite" => %w[ruby suite.rb]}, cfg["workflow_checks"])
    refute cfg.dig("workflow_tools", "Selector").key?("argv")
    assert_equal "1.0.0", cfg.dig("workflow_tools", "Selector", "version")
    assert_equal ["tests"], cfg.dig("workflow_tools", "Selector", "outputs")
  end

  def test_mirrored_checkpoint_and_restore_contain_no_host_paths_or_tool_argv
    Dir.mktmpdir("giraffe-scrub-e2e-") do |tmp|
      repo = File.join(tmp, "app")
      Dir.mkdir(repo)
      tool_script = File.join(repo, "selector.rb")
      File.write(tool_script, "puts '{}'\n")
      guide = File.join(tmp, "private_guide.md")
      File.write(guide, "Keep clean.\n")
      temper_file = File.join(tmp, "temper.json")
      File.write(temper_file, JSON.generate("context" => "+test/runs", "rows" => [], "contents" => {}, "artifacts" => [], "shapes" => {}))

      old_env = ENV.to_h
      begin
        ENV["FAKE_TEMPER_CONTEXT"] = temper_file
        ENV["FAKE_TEMPER_LOG"] = File.join(tmp, "temper.log")
        ENV["PR_GRAPH_TEMPER_BIN"] = File.expand_path("../evals/fixtures/fake_temper.rb", __dir__)

        ruby_bin = RbConfig.ruby
        config = Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
          "store" => "mirrored", "backend" => "temper", "context" => "+test/runs",
          "repo" => repo, "runs_dir" => File.join(tmp, "runs"), "github_repo" => "example/app",
          "checks" => [[ruby_bin, "-e", "true"]],
          "spec_command" => [ruby_bin, "{spec}"],
          "instructions" => [guide],
          "workflow_checks" => {"Quick" => [ruby_bin, "-e", "true"]},
          "workflow_tools" => {
            "Selector" => {
              "version" => "1.0.0", "argv" => [ruby_bin, tool_script], "role" => "selector",
              "inputs" => [], "outputs" => ["tests"],
              "capabilities" => {"network" => false, "writes" => false},
              "limits" => {"timeout_seconds" => 10, "max_output_bytes" => 1024}
            }
          }
        ))
        run = Giraffe::Run.start(config, ticket: {"id" => "GIR-112", "title" => "Scrub test", "description" => "Check mirroring."})
        status = run.sync
        assert status["synced"], "expected sync to succeed: #{status.inspect}"

        stored = JSON.parse(File.read(temper_file))
        harness_records = stored.fetch("artifacts").select { |a| a.dig("content", "config").is_a?(Hash) }
        refute_empty harness_records
        payload = JSON.generate(harness_records)
        refute_includes payload, tmp, "host temp path leaked into mirrored checkpoint"
        refute_includes payload, File.dirname(ruby_bin), "host ruby dir leaked into mirrored checkpoint"
        refute harness_records.any? { |a| a.dig("content", "config", "workflow_tools", "Selector")&.key?("argv") }

        # Restoring the scrubbed checkpoint still succeeds and produces a readable read-only run.
        dest = File.join(tmp, "restored")
        restored_path, state = Giraffe::Run.restore(run.id, where: {context: "+test/runs"}, ticket: "GIR-112", destination: dest)
        assert_equal run.id, state["run_id"]
        assert Giraffe::Run.inspected?(restored_path)
        observed = Giraffe::Observer.new(File.dirname(dest)).read(run.id)
        assert_equal run.id, observed.dig("run", "run_id")
      ensure
        ENV.replace(old_env)
      end
    end
  end
end
