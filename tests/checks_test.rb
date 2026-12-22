# frozen_string_literal: true

require "json"
require "minitest/autorun"
require "rbconfig"
require "tmpdir"
require "fileutils"
require_relative "../lib/giraffe/checks"
require_relative "../lib/giraffe/config"
require_relative "support/core_check_fixture"

class ChecksTest < Minitest::Test
  include CoreCheckFixture

  def test_unsandboxed_config_rejects_undeclared_or_malformed_commands
    [[["bin/unknown"]], "bin/test"].each do |commands|
      assert_raises(Giraffe::Error) { Giraffe::Config.new(config.data.merge("unsandboxed_checks" => commands)) }
    end
    allowed = config["checks"]
    assert_equal allowed, Giraffe::Config.new(config.data.merge("unsandboxed_checks" => allowed))["unsandboxed_checks"]
  end

  def test_suite_summaries_survive_excerpt_truncation
    result = long_passing_suites
    refute_includes result.fetch("excerpt"), "early_test.sh"
    assert_truncated_suite_summaries(result: result)
  end

  LONG_PASSING_SUITES = <<~RUBY.freeze
      puts "GIRAFFE_TEST_SUITE tests/early_test.sh 0 12 0 0 3"
      puts "x" * 14_000
      puts "GIRAFFE_TEST_SUITE tests/browser_test.sh 0 - - - 1"
    RUBY

  private def long_passing_suites
    run_script(LONG_PASSING_SUITES)
  end

  private def assert_truncated_suite_summaries(result:)
    assert_equal [
      {"suite" => "tests/early_test.sh", "exit_code" => 0, "runs" => 12, "failures" => 0, "errors" => 0, "skips" => 3},
      {"suite" => "tests/browser_test.sh", "exit_code" => 0, "runs" => nil, "failures" => nil, "errors" => nil, "skips" => 1}
    ], result.fetch("test_summary")
  end


end

class CheckToolsTest < Minitest::Test
  include CoreCheckFixture

  def test_tool_returns_declared_outputs_as_parsed_json
    result = run_tool("require 'json'; puts JSON.generate('selected' => ['a_test.rb'])")
    assert_equal "ok", result["status"]
    assert_equal 0, result["exit_code"]
    assert_equal({"selected" => ["a_test.rb"]}, result["outputs"])
  end

  def test_tool_redacts_secrets_in_structured_outputs
    result = tool_with_a_secret_in_the_reason
    assert_equal "ok", result["status"]
    reason = result["outputs"]["selected"].first["reason"]
    assert_includes reason, "[REDACTED]"
    refute_includes reason, "ghp_"
  end

  private def tool_with_a_secret_in_the_reason
    secret = "ghp_" + ("A1b2C3d4E5f6G7h8I9j0" * 2)
    result = run_tool("require 'json'; puts JSON.generate('selected' => [{'path' => 'a.rb', 'reason' => 'tok #{secret}'}])")
    result
  end

  def test_missing_tool_executable_returns_structured_failure
    tool = missing_executable_tool
    result = checks.run_tool(tmp, tool: tool)
    assert_equal "failed", result["status"]
    assert_equal 127, result["exit_code"]
    assert_empty result["outputs"]
  end

  private def missing_executable_tool
    {"argv" => ["/nonexistent/giraffe-missing-tool-bin"], "outputs" => %w[tests],
            "limits" => {"timeout_seconds" => 5, "max_output_bytes" => 1000},
            "capabilities" => {"network" => false, "writes" => false}}
  end

  def test_seatbelt_denies_writes_inside_temporary_worktree_for_read_only_tool
    skip "Seatbelt requires macOS" unless RbConfig::CONFIG["host_os"].include?("darwin")
    sandboxed = Giraffe::Checks.new({"sandbox_checks" => true, "check_timeout" => 10})
    result = sandboxed.run_tool(tmp, tool: read_only_write_attempt)
    assert_equal "failed", result["status"]
    refute File.exist?(File.join(tmp, "touched.txt"))
  end

  private def read_only_write_attempt
    {"argv" => [RbConfig.ruby, "-e", 'File.write("touched.txt", "nope"); puts "{\"ok\":true}"'],
            "outputs" => %w[ok], "limits" => {"timeout_seconds" => 10, "max_output_bytes" => 1000},
            "capabilities" => {"network" => false, "writes" => false}}
  end

  def test_unsandboxed_tool_declaring_no_network_or_writes_carries_a_capability_unenforced_warning
    result = run_tool("require 'json'; puts JSON.generate('selected' => [])")
    assert_equal "ok", result["status"]
    assert_match(/\Acapability_unenforced: .*network: false, writes: false/, result["warnings"].first)
    assert_no_warning_when_capabilities_are_granted
  end

  private def assert_no_warning_when_capabilities_are_granted
    tool = {"argv" => [RbConfig.ruby, "-e", "puts '{\"selected\":[]}'"], "outputs" => %w[selected],
            "limits" => {"timeout_seconds" => 10, "max_output_bytes" => 1000},
            "capabilities" => {"network" => true, "writes" => true}}
    refute checks.run_tool(tmp, tool: tool).key?("warnings")
  end
end

class CheckToolFailureTest < Minitest::Test
  include CoreCheckFixture

  def test_tool_failures_are_distinct_and_never_a_pass
    tool_failure_results.each do |status, results|
      results.each { |result| assert_tool_failure(status: status, result: result) }
    end
  end

  private def tool_failure_results
    {"limit" => exceeded_limit_results, "invalid" => invalid_output_results, "failed" => [run_tool("exit 3")]}
  end

  private def exceeded_limit_results
    [run_tool("sleep 5", limits: {"timeout_seconds" => 1, "max_output_bytes" => 1000}),
     run_tool('print "x" * 5000', limits: {"timeout_seconds" => 10, "max_output_bytes" => 100})]
  end

  private def invalid_output_results
    ['puts "not json"', "puts '[1]'", "puts '{}'", "puts '{\"selected\":[],\"extra\":1}'",
     "puts '{\"selected\":null}'"].map { |script| run_tool(script) }
  end

  private def assert_tool_failure(status:, result:)
    assert_equal status, result["status"]
    assert_empty result["outputs"]
    refute_equal 0, result["exit_code"] if status != "invalid"
    assert_kind_of String, result["excerpt"]
    refute_empty result["excerpt"] unless status == "failed"
  end
end

class CheckMinitestExcerptTest < Minitest::Test
  include CoreCheckFixture

  def test_early_minitest_failure_survives_passing_suites_and_redacts_secrets
    body = MINITEST_FAILURE_SCRIPT

    result = run_script(body)
    excerpt = assert_valid_bounded_excerpt(result, expected_exit: 2)

    assert_minitest_failure_details(excerpt: excerpt)
    assert_minimized_failure_output(excerpt: excerpt)
  end

  MINITEST_FAILURE_SCRIPT = <<~'RUBY'.freeze
      gh_secret = "ghp_" + ("A1b2C3d4E5f6" * 3)
      lin_secret = "lin_api_" + ("Z9y8X7w6" * 4)
      puts "== tests/harness_test.sh"
      puts "  1) Failure:"
      puts "HarnessTest#test_commit_subject_numbers_review_fix [tests/harness_test.rb:2625]:"
      puts "Expected: \"Fix review 1 (secret #{gh_secret})\""
      puts "  Actual: \"Fix review 0\""
      puts ""
      puts "120 runs, 400 assertions, 1 failures, 0 errors, 0 skips"
      puts "== tests/failure_queue_test.sh"
      puts "ok 1 - fails closed without a memory-only queue"
      puts "10 runs, 20 assertions, 0 failures, 0 errors, 0 skips"
      puts "== tests/landing_test.sh"
      320.times { |i| puts "ok #{i + 1} - passing check #{i + 1} with café padding " + ("." * 45) }
      puts "final note with #{lin_secret}"
      warn "FAILED: tests/harness_test.sh"
      exit 2
    RUBY

  private def assert_minitest_failure_details(excerpt:)
    assert_includes excerpt, "HarnessTest#test_commit_subject_numbers_review_fix"
    assert_includes excerpt, "tests/harness_test.rb:2625"
    assert_includes excerpt, 'Expected: "Fix review 1 (secret [REDACTED])"'
    assert_includes excerpt, 'Actual: "Fix review 0"'
    assert_includes excerpt, "FAILED: tests/harness_test.sh"
  end

  private def assert_minimized_failure_output(excerpt:)
    assert_includes excerpt, "... [output omitted] ..."
    refute_includes excerpt, "ghp_"
    refute_includes excerpt, "lin_api_"
    refute_includes excerpt, "A1b2C3d4E5f6"
    refute_includes excerpt, "Z9y8X7w6"
  end

  def test_multiple_failures_and_final_summary_stay_visible_without_duplicating_lines
    body = MULTIPLE_FAILURE_SCRIPT

    result = run_script(body)
    excerpt = assert_valid_bounded_excerpt(result, expected_exit: 1)

    assert_both_failures(excerpt: excerpt)
    assert_failure_suites_once(excerpt: excerpt)
  end

  MULTIPLE_FAILURE_SCRIPT = <<~RUBY.freeze
      puts "== tests/first_test.sh"
      puts "  1) Failure:"
      puts "FirstTest#test_early_case [tests/first_test.rb:12]:"
      puts "Expected: 1"
      puts "  Actual: 0"
      puts "== tests/middle_passing_test.sh"
      200.times { |i| puts "ok \#{i + 1} - filler passing output line \#{i + 1} " + ("x" * 50) }
      puts "== tests/second_test.sh"
      puts "  1) Error:"
      puts "SecondTest#test_mid_case:"
      puts "RuntimeError: mid boom"
      puts "    tests/second_test.rb:44:in 'block in test_mid_case'"
      puts "== tests/last_passing_test.sh"
      200.times { |i| puts "ok \#{i + 1} - late passing output line \#{i + 1} " + ("y" * 50) }
      warn "FAILED: tests/first_test.sh"
      warn "FAILED: tests/second_test.sh"
      exit 1
    RUBY

  private def assert_both_failures(excerpt:)
    assert_includes excerpt, "FirstTest#test_early_case [tests/first_test.rb:12]:"
    assert_includes excerpt, "Actual: 0"
    assert_includes excerpt, "SecondTest#test_mid_case:"
    assert_includes excerpt, "RuntimeError: mid boom"
  end

  private def assert_failure_suites_once(excerpt:)
    assert_includes excerpt, "FAILED: tests/first_test.sh"
    assert_includes excerpt, "FAILED: tests/second_test.sh"
    assert_equal 1, excerpt.scan("FirstTest#test_early_case").length
    assert_equal 1, excerpt.scan("SecondTest#test_mid_case:").length
  end
end

class CheckRunnerExcerptTest < Minitest::Test
  include CoreCheckFixture

  def test_other_runner_formats_and_failed_custom_sections_are_preserved
    RUNNER_FAILURE_FORMATS.each do |label, (emit_failure, expected_text)|
      assert_runner_failure_retained(label, code: emit_failure, expected_text: expected_text)
    end
  end

  private def assert_runner_failure_retained(label, code:, expected_text:)
    body = RUNNER_FAILURE_SCRIPT.call(emit_failure: code, label: label)
    excerpt = assert_valid_bounded_excerpt(run_script(body), expected_exit: 1)
    assert_includes excerpt, expected_text, "expected #{label} failure details to survive"
  end

  RUNNER_FAILURE_FORMATS = {
    "tap" => [
      'warn "not ok 4 - rejects stale manifest without mutating journal"',
      "not ok 4 - rejects stale manifest"
    ],
    "python_unittest" => [
      'warn "FAIL: test_redacts_token (tests.test_checks.ChecksTest)\nTraceback (most recent call last):\n  File \"tests/test_checks.py\", line 19, in test_redacts_token\nAssertionError: false is not true"',
      "AssertionError: false is not true"
    ],
    "node_test" => [
      'puts "  ✖ keeps review findings visible (4.12ms)\n  AssertionError [ERR_ASSERTION]: expected failure line"',
      "AssertionError [ERR_ASSERTION]: expected failure line"
    ],
    "custom_section" => [
      'puts "== tests/custom_test.sh\nchecking invariant 9\nmismatch: alpha != beta"',
      "mismatch: alpha != beta"
    ]
  }.freeze

  RUNNER_FAILURE_SCRIPT = ->(emit_failure:, label:) { <<~RUBY }
      #{emit_failure}
      puts "== tests/later_suite.sh"
      300.times { |i| puts "ok \#{i + 1} - passing suite noise \#{i + 1} " + ("." * 50) }
      warn "FAILED: tests/custom_test.sh" if #{(label == "custom_section").inspect}
      exit 1
    RUBY


  def test_passing_lines_mentioning_failure_do_not_displace_the_real_early_failure
    excerpt = assert_valid_bounded_excerpt(run_script(MISLEADING_PASSING_LINES_SCRIPT), expected_exit: 1)

    assert_includes excerpt, "TargetTest#test_real_bug [tests/target_test.rb:88]:"
    assert_includes excerpt, "Actual: :broken"
    assert_includes excerpt, "FAILED: tests/target_test.sh"
    refute_includes excerpt, "handles failure queue case 1 "
  end

  MISLEADING_PASSING_LINES_SCRIPT = <<~RUBY.freeze
      puts "== tests/failure_queue_test.sh"
      120.times { |i| puts "ok \#{i + 1} - handles failure queue case \#{i + 1} " + ("." * 50) }
      puts "12 runs, 18 assertions, 0 failures, 0 errors, 0 skips"
      puts "== tests/target_test.sh"
      puts "  1) Failure:"
      puts "TargetTest#test_real_bug [tests/target_test.rb:88]:"
      puts "Expected: :ok"
      puts "  Actual: :broken"
      puts "== tests/more_passing_test.sh"
      300.times { |i| puts "ok \#{i + 1} - passes failure check \#{i + 1} " + ("." * 50) }
      warn "FAILED: tests/target_test.sh"
      exit 1
    RUBY
end

class CheckUtf8ExcerptTest < Minitest::Test
  include CoreCheckFixture

  def test_huge_multibyte_early_failure_stays_valid_utf8_and_keeps_header_and_summary
    assert_multiline_utf8_excerpt
    assert_wide_utf8_excerpt
  end

  private def assert_multiline_utf8_excerpt
    excerpt = assert_valid_bounded_excerpt(run_script(MULTILINE_UTF8_FAILURE_SCRIPT), expected_exit: 1)
    assert_includes excerpt, "HugeTest#test_large_diff [tests/huge_test.rb:19]:"
    assert_includes excerpt, "FAILED: tests/huge_test.sh"

  end

  private def assert_wide_utf8_excerpt
    wide_excerpt = assert_valid_bounded_excerpt(run_script(WIDE_UTF8_FAILURE_SCRIPT), expected_exit: 1)
    assert_includes wide_excerpt, "SingleLineTest#test_wide [tests/wide_test.rb:7]:"
    assert_includes wide_excerpt, "FAILED: tests/wide_test.sh"
  end

  MULTILINE_UTF8_FAILURE_SCRIPT = <<~RUBY.freeze
      puts "== tests/huge_test.sh"
      puts "  1) Failure:"
      puts "HugeTest#test_large_diff [tests/huge_test.rb:19]:"
      25.times { |i| puts "Expected line \#{i}: " + ("é🔥" * 160) }
      puts "== tests/tail_suite.sh"
      200.times { |i| puts "ok \#{i + 1} - tail line \#{i + 1} " + ("." * 40) }
      warn "FAILED: tests/huge_test.sh"
      exit 1
    RUBY

  WIDE_UTF8_FAILURE_SCRIPT = <<~RUBY.freeze
      puts "  1) Failure: SingleLineTest#test_wide [tests/wide_test.rb:7]: " + ("é🔥" * 3_500)
      warn "FAILED: tests/wide_test.sh"
      exit 1
    RUBY

  def test_secrets_crossing_early_and_tail_cut_boundaries_are_never_left_partial
    excerpt = assert_valid_bounded_excerpt(run_script(redaction_boundary_script), expected_exit: 1)

    assert_includes excerpt, "BoundaryTest#test_boundary [tests/boundary_test.rb:3]:"
    assert_includes excerpt, "FAILED: tests/boundary_test.sh"
    assert_no_partial_secrets(excerpt: excerpt)
  end

  BOUNDARY_SCRIPT = ->(prefix:, pad:) { <<~RUBY }
      early_token = "ghp_" + ("M9n8B7v6C5x4Z3l2K1j0" * 2)
      tail_token = "sk-ant-" + "Q1w2E3r4T5y6U7i8O9p0"
      puts #{(prefix + pad + " ").inspect} + early_token
      puts "== tests/padding_test.sh"
      220.times { |i| puts "ok \#{i + 1} - padding \#{i + 1} " + ("p" * 40) }
      puts "tail " + ("z" * 40) + " " + tail_token + " " + ("z" * 2_985) + " END"
      warn "FAILED: tests/boundary_test.sh"
      exit 1
    RUBY

  private def redaction_boundary_script
    prefix = "1) Failure:\nBoundaryTest#test_boundary [tests/boundary_test.rb:3]:\nExpected: "
    pad = "a" * (8_965 - prefix.bytesize)
    body = BOUNDARY_SCRIPT.call(prefix: prefix, pad: pad)
    body
  end

  private def assert_no_partial_secrets(excerpt:)
    refute_includes excerpt, "ghp_"
    refute_includes excerpt, "M9n8B7v6"
    refute_includes excerpt, "sk-ant-"
    refute_includes excerpt, "Q1w2E3r4"
  end
end

class CheckTailExcerptTest < Minitest::Test
  include CoreCheckFixture

  def test_late_failures_and_passing_checks_keep_plain_tail_and_unrecognized_failures_keep_head_and_tail
    assert_passing_tail_excerpt

    assert_late_failure_excerpt

    assert_unrecognized_failure_excerpt
  end

  private def assert_passing_tail_excerpt
    passing = run_script('print "." * 20_000 + "ok_end"')
    assert_equal "#{'.' * 11_994}ok_end", assert_valid_bounded_excerpt(passing, expected_exit: 0)
  end

  LATE_FAILURE_SCRIPT = <<~RUBY.freeze
      puts "== tests/early_passing.sh"
      300.times { |i| puts "ok \#{i + 1} - early passing \#{i + 1} " + ("." * 50) }
      puts "== tests/late_failing.sh"
      puts "  1) Failure:"
      puts "LateTest#test_end [tests/late_test.rb:5]:"
      puts "Expected: true"
      puts "  Actual: false"
      warn "FAILED: tests/late_failing.sh"
      exit 1
    RUBY

  private def assert_late_failure_excerpt
    late_failure = LATE_FAILURE_SCRIPT

    late_excerpt = assert_valid_bounded_excerpt(run_script(late_failure), expected_exit: 1)
    assert_includes late_excerpt, "LateTest#test_end [tests/late_test.rb:5]:"
    refute_includes late_excerpt, "... [output omitted] ..."
  end

  COMPILER_FAILURE_SCRIPT = <<~RUBY.freeze
      puts "HEAD_MARKER: unusual compiler diagnostic start"
      400.times { |i| puts "detail line \#{i + 1} " + ("d" * 45) }
      puts "TAIL_MARKER: unusual diagnostic finish"
      exit 1
    RUBY

  private def assert_unrecognized_failure_excerpt
    unrecognized = COMPILER_FAILURE_SCRIPT

    unrecognized_excerpt = assert_valid_bounded_excerpt(run_script(unrecognized), expected_exit: 1)
    assert_includes unrecognized_excerpt, "HEAD_MARKER: unusual compiler diagnostic start"
    assert_includes unrecognized_excerpt, "TAIL_MARKER: unusual diagnostic finish"
    assert_includes unrecognized_excerpt, "... [output omitted] ..."
  end
end

class TargetRubyResolutionTest < Minitest::Test
  include CoreCheckFixture

  def test_config_accepts_and_validates_ignored_checks_and_screen_check_paths
    %w[ignored_checks screen_check_paths].each { |key| assert_string_list_validation(key) }
  end

  def test_target_ruby_resolves_across_version_files_and_managers
    assert_resolves_manager(file: ".ruby-version", body: "3.3.5\n", manager: :mise, dir: "installs/ruby/3.3.5")
    assert_resolves_manager(file: ".tool-versions", body: "ruby 3.3.4\n", manager: :rbenv, dir: "versions/3.3.4")
    assert_resolves_manager(file: "mise.toml", body: "[tools]\nruby = \"3.2\"\n", manager: :asdf, dir: "installs/ruby/3.2.6")
    assert_resolves_manager(file: ".ruby-version", body: "ruby-3.3.2\n", manager: :chruby, dir: ".rubies/ruby-3.3.2")
    assert_resolves_manager(file: ".ruby-version", body: "3.3.1\n", manager: :rvm, dir: "rubies/ruby-3.3.1")
  end

  def test_project_ruby_and_the_bundled_selector_use_their_own_interpreters
    install_fake_ruby(root: File.join(tmp, "mise-root"), rel: "installs/ruby/3.3.9")
    File.write(File.join(tmp, ".ruby-version"), "3.3.9\n")
    project, *selectors = with_env("MISE_DATA_DIR" => File.join(tmp, "mise-root")) { checks.run(tmp, commands: interpreter_probes) }
    assert_equal "fake", project["excerpt"].strip
    selectors.each { |selector| assert_match(/\AUsage: giraffe-auspecs-selector /, selector["excerpt"]) }
  end

  def test_engine_library_path_is_scrubbed_in_check_output
    libs = [File.join(tmp, "lib"), File.join(tmp, "other")].join(File::PATH_SEPARATOR)
    result = with_env("RUBYLIB" => libs) { run_script('puts ENV.fetch("GIRAFFE_RUBYLIB")') }
    assert_equal "$GIRAFFE_RUBYLIB", result["excerpt"].strip
  end

  def test_project_commands_do_not_inherit_the_controllers_ruby_environment_or_tokens
    private_env = {"RUBYLIB" => "controller/lib", "RUBYOPT" => "-rcontroller", "GITHUB_TOKEN" => "example"}
    result = with_env(private_env) { run_script('puts (ENV.keys & %w[RUBYLIB RUBYOPT GITHUB_TOKEN]).inspect') }
    assert_equal 0, result["exit_code"]
    assert_equal "[]", result["excerpt"].strip
  end

  def test_checks_keep_system_commands_when_the_parent_has_no_path
    result = with_env("PATH" => nil) { checks.run(tmp, commands: [%w[echo ready]]).first }
    assert_equal "ready", result["excerpt"].strip
  end

  private

  def interpreter_probes
    selector = %w[giraffe-auspecs-selector --help]
    [%w[ruby -v], selector, ["env", *selector], ["sh", "-c", selector.join(" ")]]
  end

  def assert_string_list_validation(key)
    assert_equal ["ok/*"], Giraffe::Config.new(config.data.merge(key => ["ok/*"]))[key]
    ["bad", [""], [1]].each { |bad| assert_raises(Giraffe::Error) { Giraffe::Config.new(config.data.merge(key => bad)) } }
  end

  def assert_resolves_manager(file:, body:, manager:, dir:)
    project = File.join(tmp, "proj-#{manager}")
    home = File.join(tmp, "home-#{manager}")
    FileUtils.mkdir_p(project)
    File.write(File.join(project, file), body)
    assert_equal install_fake_ruby(root: home, rel: dir), Giraffe::Sandbox::RubyPaths.new(cwd: project, env: manager_env(manager, home: home), home: home).target_bin_dir
  end

  def manager_env(manager, home:)
    {mise: {"MISE_DATA_DIR" => home}, rbenv: {"RBENV_ROOT" => home}, asdf: {"ASDF_DATA_DIR" => home}, chruby: {}, rvm: {"rvm_path" => home}}.fetch(manager)
  end

  def install_fake_ruby(root:, rel:)
    bin = File.join(root, rel, "bin")
    FileUtils.mkdir_p(bin)
    File.write(File.join(bin, "ruby"), "#!/bin/sh\necho fake\n")
    File.chmod(0o755, File.join(bin, "ruby"))
    bin
  end

  def with_env(values)
    saved = ENV.to_h.slice(*values.keys)
    ENV.update(values)
    yield
  ensure
    values.each_key { |key| saved.key?(key) ? ENV[key] = saved[key] : ENV.delete(key) }
  end
end
