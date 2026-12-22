# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/checks"
require_relative "../lib/giraffe/mirror_scrub"
require_relative "../lib/giraffe/workflows/tool_store"
require_relative "support/doctor_fixture"

class PortableToolEnvTest < Minitest::Test
  include DoctorFixture

  SELECTOR = %w[giraffe-auspecs-selector --help].freeze

  def test_doctor_finds_bundled_checks_but_does_not_offer_them_to_setup
    path = write_valid_config("checks" => [SELECTOR])
    assert_equal "pass", check(doctor(path: path, env: {"PATH" => "/usr/bin:/bin"}), id: "check_executables")["status"]
    path = write_valid_config("setup_commands" => [SELECTOR])
    assert_equal "fail", check(doctor(path: path, env: {"PATH" => "/usr/bin:/bin"}), id: "check_executables")["status"]
  end

  def test_networked_check_runs_the_selector_with_only_the_system_path
    result = checks.run(repo, commands: [SELECTOR], network: true).first
    assert_equal 0, result["exit_code"], result["excerpt"]
    assert_match(/\AUsage: giraffe-auspecs-selector /, result["excerpt"])
    assert_equal SELECTOR, result["command"]
  end

  def test_the_engine_test_suite_does_not_shadow_the_system_test_command
    results = checks.run(repo, commands: [%w[test -f README.md], %w[env test -f missing]])
    assert_equal [0, 1], results.map { |row| row["exit_code"] }
    assert_equal ["", ""], results.map { |row| row["excerpt"] }
  end

  def test_engine_paths_are_redacted_before_check_evidence_is_kept
    argv = ["sh", "-c", 'printf "%s\\n" "$GIRAFFE_ROOT/bin" "$GIRAFFE_RUBY"']
    result = checks.run(repo, commands: [argv]).first
    assert_equal 0, result["exit_code"]
    assert_equal "$GIRAFFE_ROOT/bin\n$GIRAFFE_RUBY\n", result["excerpt"]
    assert_private(JSON.generate(result))
  end

  def test_nested_tool_outputs_are_scrubbed_before_storage_and_mirroring
    result = checks.run_tool(repo, tool: reporting_tool)
    assert_equal "ok", result["status"], result["excerpt"]
    assert_equal [{"$GIRAFFE_ROOT" => "$GIRAFFE_RUBY"}], result.dig("outputs", "report")
    assert_private(JSON.generate(result))
    assert_stored_privately(result["outputs"])
  end

  private

  def checks
    env = {"PATH" => "/usr/bin:/bin", "GIRAFFE_RUBY" => "wrong", "GIRAFFE_ROOT" => "wrong"}
    Giraffe::Checks.new({"check_timeout" => 10, "check_env" => env, "sandbox_checks" => RUBY_PLATFORM.include?("darwin")})
  end

  def reporting_tool
    report = 'puts JSON.generate(report: [{ENV.fetch("GIRAFFE_ROOT") => ENV.fetch("GIRAFFE_RUBY")}])'
    {"argv" => ["sh", "-c", 'exec "$GIRAFFE_RUBY" -rjson -e "$1"', "probe", report], "outputs" => ["report"],
     "limits" => {"timeout_seconds" => 10, "max_output_bytes" => 4096}, "capabilities" => {"network" => true, "writes" => false}}
  end

  def assert_stored_privately(outputs)
    record = Giraffe::Workflows::ToolStore.store(tmp, attempt_id: "probe", outputs: outputs)
    assert_private(File.read(File.join(tmp, record.fetch("outputs_ref"))))
    state = {"config" => {"checks" => [SELECTOR]}, "runtime" => {"workflow_progress" => {"probe" => record}}}
    assert_private(JSON.generate(Giraffe::MirrorScrub.state(state)))
  end

  def assert_private(json)
    refute_includes json, File.realpath("..", __dir__)
    refute_includes json, RbConfig.ruby
    assert_nil PrGraph::ContentScan.violation(JSON.parse(json), json)
  end
end

# A bundle that ships only bin/giraffe plus scripts/ and lib/, booted without the caller's Ruby or gem environment.
class VendoredToolEnvTest < Minitest::Test
  ROOT = File.realpath("..", __dir__)
  BOOT = <<~'RUBY'
    require "giraffe/checks"
    config = {"sandbox_checks" => RUBY_PLATFORM.include?("darwin"), "check_env" => {"RUBYOPT" => "-rbundle_probe"}}
    tool = {"argv" => %w[env giraffe-auspecs-selector --config], "outputs" => %w[tests fallback reason],
            "limits" => {"timeout_seconds" => 10, "max_output_bytes" => 4096}, "capabilities" => {"network" => true, "writes" => false}}
    puts JSON.generate(Giraffe::Checks.new(config).run_tool(Dir.pwd, tool: tool))
  RUBY

  PROBE = <<~'RUBY'
    root = File.realpath("..", __dir__)
    abort "wrong engine" unless ENV.fetch("GIRAFFE_ROOT") == root
    abort "wrong interpreter" unless ENV.fetch("GIRAFFE_RUBY") == RbConfig.ruby
    abort "wrong PATH" unless ENV.fetch("PATH").split(File::PATH_SEPARATOR).first == File.join(root, "bin")
    abort "wrong library path" unless ENV.fetch("RUBYLIB") == [__dir__, File.join(root, "extra")].join(File::PATH_SEPARATOR)
    abort "read outside engine code" if RUBY_PLATFORM.include?("darwin") && File.readable?(File.join(root, "private"))
    abort "writable engine" if RUBY_PLATFORM.include?("darwin") && File.writable?(File.join(root, "scripts"))
  RUBY

  def test_a_clean_bundle_runs_by_name_with_its_own_ruby_and_library_path
    result = Dir.mktmpdir("giraffe bundle ") { |dir| boot(File.realpath(dir)) }
    assert_equal "ok", result["status"], result["excerpt"]
    assert_equal [[], true], result.fetch("outputs").values_at("tests", "fallback")
    assert_match(/\Ainvalid_request: /, result.dig("outputs", "reason"))
  end

  private

  def boot(home)
    root = File.join(home, "vendor", "giraffe-rb")
    stage(root)
    env = {"HOME" => home, "PATH" => "/usr/bin:/bin", "RUBYLIB" => %w[lib extra].map { |dir| File.join(root, dir) }.join(File::PATH_SEPARATOR)}
    project = File.join(home, "project").tap { |dir| Dir.mkdir(dir) }
    run_bundle(env, cwd: project)
  end

  def run_bundle(env, cwd:)
    out, err, status = Open3.capture3(env, RbConfig.ruby, "-e", BOOT, chdir: cwd, unsetenv_others: true)
    assert_predicate status, :success?, err
    JSON.parse(out)
  end

  def stage(root)
    FileUtils.mkdir_p(File.join(root, "bin"))
    FileUtils.cp(File.join(ROOT, "bin", "giraffe"), File.join(root, "bin"))
    FileUtils.cp_r(%w[lib scripts].map { |dir| File.join(ROOT, dir) }, root)
    File.write(File.join(root, "private"), "private")
    File.write(File.join(root, "lib", "bundle_probe.rb"), PROBE)
  end
end
