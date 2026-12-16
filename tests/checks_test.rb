# frozen_string_literal: true

require "json"
require "minitest/autorun"
require "rbconfig"
require "tmpdir"
require "fileutils"
require_relative "../lib/giraffe/checks"
require_relative "../lib/giraffe/config"

class ChecksTest < Minitest::Test
  def setup
    @tmp = Dir.mktmpdir("giraffe-checks-test-")
    @command = Giraffe::Command.new
    @checks = Giraffe::Checks.new(config, command: @command)
  end

  def teardown
    FileUtils.remove_entry(@tmp)
  end

  def config
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local",
      "repo" => @tmp,
      "runs_dir" => File.join(@tmp, "runs"),
      "github_repo" => "example/app",
      "sandbox_checks" => false,
      "checks" => [[RbConfig.ruby, "-e", "exit 0"]],
      "spec_command" => [RbConfig.ruby, "{spec}"]
    ))
  end

  def run_script(body)
    @checks.run(@tmp, commands: [[RbConfig.ruby, "-e", body]]).first
  end

  def test_unsandboxed_config_rejects_undeclared_or_malformed_commands
    [[["bin/unknown"]], "bin/test"].each do |commands|
      assert_raises(Giraffe::Error) { Giraffe::Config.new(config.data.merge("unsandboxed_checks" => commands)) }
    end
    allowed = config["checks"]
    assert_equal allowed, Giraffe::Config.new(config.data.merge("unsandboxed_checks" => allowed))["unsandboxed_checks"]
  end

  def test_suite_summaries_survive_excerpt_truncation
    result = run_script(<<~RUBY)
      puts "GIRAFFE_TEST_SUITE tests/early_test.sh 0 12 0 0 3"
      puts "x" * 14_000
      puts "GIRAFFE_TEST_SUITE tests/browser_test.sh 0 - - - 1"
    RUBY
    refute_includes result.fetch("excerpt"), "early_test.sh"
    assert_equal [
      {"suite" => "tests/early_test.sh", "exit_code" => 0, "runs" => 12, "failures" => 0, "errors" => 0, "skips" => 3},
      {"suite" => "tests/browser_test.sh", "exit_code" => 0, "runs" => nil, "failures" => nil, "errors" => nil, "skips" => 1}
    ], result.fetch("test_summary")
  end

  def run_tool(body, outputs: %w[selected], limits: {"timeout_seconds" => 10, "max_output_bytes" => 10_000})
    tool = {"argv" => [RbConfig.ruby, "-e", body], "outputs" => outputs, "limits" => limits,
            "capabilities" => {"network" => false, "writes" => false}}
    @checks.run_tool(@tmp, tool: tool)
  end

  def test_tool_returns_declared_outputs_as_parsed_json
    result = run_tool("require 'json'; puts JSON.generate('selected' => ['a_test.rb'])")
    assert_equal "ok", result["status"]
    assert_equal 0, result["exit_code"]
    assert_equal({"selected" => ["a_test.rb"]}, result["outputs"])
  end

  def test_tool_redacts_secrets_in_structured_outputs
    secret = "ghp_" + ("A1b2C3d4E5f6G7h8I9j0" * 2)
    result = run_tool("require 'json'; puts JSON.generate('selected' => [{'path' => 'a.rb', 'reason' => 'tok #{secret}'}])")
    assert_equal "ok", result["status"]
    reason = result["outputs"]["selected"].first["reason"]
    assert_includes reason, "[REDACTED]"
    refute_includes reason, "ghp_"
  end

  def test_missing_tool_executable_returns_structured_failure
    tool = {"argv" => ["/nonexistent/giraffe-missing-tool-bin"], "outputs" => %w[tests],
            "limits" => {"timeout_seconds" => 5, "max_output_bytes" => 1000},
            "capabilities" => {"network" => false, "writes" => false}}
    result = @checks.run_tool(@tmp, tool: tool)
    assert_equal "failed", result["status"]
    assert_equal 127, result["exit_code"]
    assert_empty result["outputs"]
  end

  def test_seatbelt_denies_writes_inside_temporary_worktree_for_read_only_tool
    skip "Seatbelt requires macOS" unless RbConfig::CONFIG["host_os"].include?("darwin")
    sandboxed = Giraffe::Checks.new({"sandbox_checks" => true, "check_timeout" => 10})
    tool = {"argv" => [RbConfig.ruby, "-e", 'File.write("touched.txt", "nope"); puts "{\"ok\":true}"'],
            "outputs" => %w[ok], "limits" => {"timeout_seconds" => 10, "max_output_bytes" => 1000},
            "capabilities" => {"network" => false, "writes" => false}}
    result = sandboxed.run_tool(@tmp, tool: tool)
    assert_equal "failed", result["status"]
    refute File.exist?(File.join(@tmp, "touched.txt"))
  end

  def test_unsandboxed_tool_declaring_no_network_or_writes_carries_a_capability_unenforced_warning
    result = run_tool("require 'json'; puts JSON.generate('selected' => [])")
    assert_equal "ok", result["status"]
    assert_match(/\Acapability_unenforced: .*network: false, writes: false/, result["warnings"].first)
    tool = {"argv" => [RbConfig.ruby, "-e", "puts '{\"selected\":[]}'"], "outputs" => %w[selected],
            "limits" => {"timeout_seconds" => 10, "max_output_bytes" => 1000},
            "capabilities" => {"network" => true, "writes" => true}}
    refute @checks.run_tool(@tmp, tool: tool).key?("warnings")
  end

  def test_tool_failures_are_distinct_and_never_a_pass
    cases = {
      "limit" => [run_tool("sleep 5", limits: {"timeout_seconds" => 1, "max_output_bytes" => 1000}),
                  run_tool('print "x" * 5000', limits: {"timeout_seconds" => 10, "max_output_bytes" => 100})],
      "invalid" => [run_tool('puts "not json"'), run_tool("puts '[1]'"), run_tool("puts '{}'"),
                    run_tool("puts '{\"selected\":[],\"extra\":1}'"), run_tool("puts '{\"selected\":null}'")],
      "failed" => [run_tool("exit 3")]
    }
    cases.each do |status, results|
      results.each do |result|
        assert_equal status, result["status"]
        assert_empty result["outputs"]
        refute_equal 0, result["exit_code"] if status != "invalid"
        assert_kind_of String, result["excerpt"]
        refute_empty result["excerpt"] unless status == "failed"
      end
    end
  end

  def assert_valid_bounded_excerpt(result, expected_exit:)
    excerpt = result.fetch("excerpt")
    assert_equal expected_exit, result["exit_code"]
    assert excerpt.valid_encoding?, "excerpt must remain valid UTF-8"
    assert_operator excerpt.bytesize, :<=, Giraffe::Checks::EXCERPT_LIMIT
    assert_nil PrGraph::ContentScan.violation(result, JSON.generate(result))
    excerpt
  end

  def test_early_minitest_failure_survives_passing_suites_and_redacts_secrets
    body = <<~'RUBY'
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

    result = run_script(body)
    excerpt = assert_valid_bounded_excerpt(result, expected_exit: 2)

    assert_includes excerpt, "HarnessTest#test_commit_subject_numbers_review_fix"
    assert_includes excerpt, "tests/harness_test.rb:2625"
    assert_includes excerpt, 'Expected: "Fix review 1 (secret [REDACTED])"'
    assert_includes excerpt, 'Actual: "Fix review 0"'
    assert_includes excerpt, "FAILED: tests/harness_test.sh"
    assert_includes excerpt, "... [output omitted] ..."
    refute_includes excerpt, "ghp_"
    refute_includes excerpt, "lin_api_"
    refute_includes excerpt, "A1b2C3d4E5f6"
    refute_includes excerpt, "Z9y8X7w6"
  end

  def test_multiple_failures_and_final_summary_stay_visible_without_duplicating_lines
    body = <<~RUBY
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

    result = run_script(body)
    excerpt = assert_valid_bounded_excerpt(result, expected_exit: 1)

    assert_includes excerpt, "FirstTest#test_early_case [tests/first_test.rb:12]:"
    assert_includes excerpt, "Actual: 0"
    assert_includes excerpt, "SecondTest#test_mid_case:"
    assert_includes excerpt, "RuntimeError: mid boom"
    assert_includes excerpt, "FAILED: tests/first_test.sh"
    assert_includes excerpt, "FAILED: tests/second_test.sh"
    assert_equal 1, excerpt.scan("FirstTest#test_early_case").length
    assert_equal 1, excerpt.scan("SecondTest#test_mid_case:").length
  end

  def test_other_runner_formats_and_failed_custom_sections_are_preserved
    formats = {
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
    }

    formats.each do |label, (emit_failure, expected_text)|
      body = <<~RUBY
        #{emit_failure}
        puts "== tests/later_suite.sh"
        300.times { |i| puts "ok \#{i + 1} - passing suite noise \#{i + 1} " + ("." * 50) }
        warn "FAILED: tests/custom_test.sh" if #{(label == "custom_section").inspect}
        exit 1
      RUBY

      result = run_script(body)
      excerpt = assert_valid_bounded_excerpt(result, expected_exit: 1)
      assert_includes excerpt, expected_text, "expected #{label} failure details to survive"
    end
  end

  def test_passing_lines_mentioning_failure_do_not_displace_the_real_early_failure
    body = <<~RUBY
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

    result = run_script(body)
    excerpt = assert_valid_bounded_excerpt(result, expected_exit: 1)

    assert_includes excerpt, "TargetTest#test_real_bug [tests/target_test.rb:88]:"
    assert_includes excerpt, "Actual: :broken"
    assert_includes excerpt, "FAILED: tests/target_test.sh"
    refute_includes excerpt, "handles failure queue case 1 "
  end

  def test_huge_multibyte_early_failure_stays_valid_utf8_and_keeps_header_and_summary
    multiline = <<~RUBY
      puts "== tests/huge_test.sh"
      puts "  1) Failure:"
      puts "HugeTest#test_large_diff [tests/huge_test.rb:19]:"
      25.times { |i| puts "Expected line \#{i}: " + ("é🔥" * 160) }
      puts "== tests/tail_suite.sh"
      200.times { |i| puts "ok \#{i + 1} - tail line \#{i + 1} " + ("." * 40) }
      warn "FAILED: tests/huge_test.sh"
      exit 1
    RUBY

    excerpt = assert_valid_bounded_excerpt(run_script(multiline), expected_exit: 1)
    assert_includes excerpt, "HugeTest#test_large_diff [tests/huge_test.rb:19]:"
    assert_includes excerpt, "FAILED: tests/huge_test.sh"

    single_line = <<~RUBY
      puts "  1) Failure: SingleLineTest#test_wide [tests/wide_test.rb:7]: " + ("é🔥" * 3_500)
      warn "FAILED: tests/wide_test.sh"
      exit 1
    RUBY

    wide_excerpt = assert_valid_bounded_excerpt(run_script(single_line), expected_exit: 1)
    assert_includes wide_excerpt, "SingleLineTest#test_wide [tests/wide_test.rb:7]:"
    assert_includes wide_excerpt, "FAILED: tests/wide_test.sh"
  end

  def test_secrets_crossing_early_and_tail_cut_boundaries_are_never_left_partial
    prefix = "1) Failure:\nBoundaryTest#test_boundary [tests/boundary_test.rb:3]:\nExpected: "
    pad = "a" * (8_965 - prefix.bytesize)
    body = <<~RUBY
      early_token = "ghp_" + ("M9n8B7v6C5x4Z3l2K1j0" * 2)
      tail_token = "sk-ant-" + "Q1w2E3r4T5y6U7i8O9p0"
      puts #{(prefix + pad + " ").inspect} + early_token
      puts "== tests/padding_test.sh"
      220.times { |i| puts "ok \#{i + 1} - padding \#{i + 1} " + ("p" * 40) }
      puts "tail " + ("z" * 40) + " " + tail_token + " " + ("z" * 2_985) + " END"
      warn "FAILED: tests/boundary_test.sh"
      exit 1
    RUBY

    result = run_script(body)
    excerpt = assert_valid_bounded_excerpt(result, expected_exit: 1)

    assert_includes excerpt, "BoundaryTest#test_boundary [tests/boundary_test.rb:3]:"
    assert_includes excerpt, "FAILED: tests/boundary_test.sh"
    refute_includes excerpt, "ghp_"
    refute_includes excerpt, "M9n8B7v6"
    refute_includes excerpt, "sk-ant-"
    refute_includes excerpt, "Q1w2E3r4"
  end

  def test_late_failures_and_passing_checks_keep_plain_tail_and_unrecognized_failures_keep_head_and_tail
    passing = run_script('print "." * 20_000 + "ok_end"')
    assert_equal "#{'.' * 11_994}ok_end", assert_valid_bounded_excerpt(passing, expected_exit: 0)

    late_failure = <<~RUBY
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

    late_excerpt = assert_valid_bounded_excerpt(run_script(late_failure), expected_exit: 1)
    assert_includes late_excerpt, "LateTest#test_end [tests/late_test.rb:5]:"
    refute_includes late_excerpt, "... [output omitted] ..."

    unrecognized = <<~RUBY
      puts "HEAD_MARKER: unusual compiler diagnostic start"
      400.times { |i| puts "detail line \#{i + 1} " + ("d" * 45) }
      puts "TAIL_MARKER: unusual diagnostic finish"
      exit 1
    RUBY

    unrecognized_excerpt = assert_valid_bounded_excerpt(run_script(unrecognized), expected_exit: 1)
    assert_includes unrecognized_excerpt, "HEAD_MARKER: unusual compiler diagnostic start"
    assert_includes unrecognized_excerpt, "TAIL_MARKER: unusual diagnostic finish"
    assert_includes unrecognized_excerpt, "... [output omitted] ..."
  end
end
