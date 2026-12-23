# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/harness_fixture"
require_relative "../lib/giraffe/build_interruptions"
require_relative "../lib/giraffe/config"
require_relative "../lib/giraffe/mirror_scrub"
require_relative "../lib/giraffe/steps/build/interruption_context"
require_relative "../lib/giraffe/steps/build/repo_checks"

class BuildInterruptionContextTest < Minitest::Test
  Context = Giraffe::Steps::Build::InterruptionContext

  def test_metadata_redacts_secrets_and_extracts_timeout_seconds
    secret = "ghp_" + ("a" * 36)
    meta = Context.metadata(Giraffe::CommandLimit.new("claude timed out after 900s (token #{secret})"))
    assert_equal 900, meta["timeout_seconds"]
    assert_includes meta["detail"], "[REDACTED]"
    refute_includes meta["detail"], secret
  end

  def test_metadata_ignores_non_timeout_errors_and_handles_fractional_seconds
    assert_equal({}, Context.metadata(Giraffe::MaxTurns.new("limit reached")))
    meta = Context.metadata(Giraffe::CommandLimit.new("claude timed out after 12.5s"))
    assert_equal 12.5, meta["timeout_seconds"]
  end

  def test_output_cap_command_limit_omits_timeout_guidance
    detail = "claude output exceeds 2000000 bytes"
    payload = Context.build("reason" => "timeout", "modified" => ["app.rb"], "untracked" => [], "detail" => detail)
    assert_equal detail, payload["detail"]
    refute payload.key?("timeout_seconds")
    refute payload.key?("guidance")
  end

  def test_timeout_detail_scrubs_local_executable_paths_and_mirror_scrub_matches
    raw = "/opt/local/bin/claude timed out after 900s"
    assert_equal "claude timed out after 900s", Context.metadata(Giraffe::CommandLimit.new(raw))["detail"]
    scrubbed = Giraffe::MirrorScrub.runtime("interruptions" => {"k" => {"detail" => raw}})
    assert_equal "claude timed out after 900s", scrubbed.dig("interruptions", "k", "detail")
  end

  def test_build_bounds_paths_and_detail_bytes_with_valid_utf8
    many = (1..25).map { |i| "lib/file_#{i}.rb" }
    long = "timed out after 60s " + ("café " * 200)
    payload = Context.build("reason" => "timeout", "modified" => many, "untracked" => many, "detail" => long)
    assert_bounded_payload(payload, many: many)
  end

  def test_build_omits_timeout_fields_for_non_timeout_interruptions
    payload = Context.build("reason" => "questions", "modified" => ["a.rb"], "untracked" => ["b.txt"])
    assert_equal({"reason" => "questions", "modified_paths" => ["a.rb"], "untracked_paths" => ["b.txt"]}, payload)
    refute payload.key?("guidance")
  end

  def test_build_redacts_secrets_in_timeout_detail_and_paths
    secret = "lin_api_" + ("b" * 32)
    payload = Context.build("reason" => "timeout", "modified" => ["lib/#{secret}.rb"], "untracked" => [], "detail" => "timed out after 45s #{secret}")
    assert_equal 45, payload["timeout_seconds"]
    refute_includes payload["detail"], secret
    refute_includes payload["modified_paths"].first, secret
  end

  def test_repo_checks_and_mirror_scrub_handle_changed_test_command
    assert_nil Giraffe::Steps::Build::RepoChecks.payload({"checks" => [["true"]]})["changed_test_command"]
    cmd = ["/opt/tools/run_changed", "--fast"]
    assert_equal cmd, Giraffe::Steps::Build::RepoChecks.payload({"changed_test_command" => cmd})["changed_test_command"]
    scrubbed = Giraffe::MirrorScrub.scrub_config({"changed_test_command" => cmd})
    assert_equal ["run_changed", "--fast"], scrubbed["changed_test_command"]
  end

  def test_build_prompt_documents_targeted_tests_and_timeout_recovery
    prompt = File.read(File.expand_path("../prompts/build.md", __dir__))
    assert_includes prompt, "changed_test_command"
    assert_includes prompt, "interrupted edits"
    assert_includes prompt, "full-suite"
    assert_includes prompt, "Never run the whole suite: no command that globs or requires every test file (such as `tests/**/*_test.rb`"
  end

  private def assert_bounded_payload(payload, many:)
    assert_equal [many.first(Context::MAX_PATHS), 25, 25], payload.values_at("modified_paths", "total_modified_paths", "total_untracked_paths")
    assert_operator payload["detail"].bytesize, :<=, Context::MAX_DETAIL_BYTES
    assert payload["detail"].valid_encoding?
    assert_includes payload["guidance"], "changed_test_command"
  end
end

class HarnessBuildTimeoutRecoveryContextTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_clean_attempt_omits_interruption_context_and_unconfigured_changed_test_command
    run = start
    execute(run, data: script)
    inputs = build_inputs(calls_to("build").first)
    refute inputs.key?("interrupted_edits")
    refute inputs.fetch("repo_checks").key?("changed_test_command")
  end

  def test_retry_after_timeout_injects_redacted_context_and_changed_test_command
    secret = "sk-ant-" + ("x" * 24)
    cmd = [RbConfig.ruby, "-e", "exit 0"]
    run, runner = run_timeout_then_resume(secret: secret, changed_test_command: cmd)
    assert_timeout_recorded(run, secret: secret)
    assert_retry_prompt(runner, secret: secret, changed_test_command: cmd)
  end

  def test_config_rejects_invalid_changed_test_command
    error = assert_raises(Giraffe::Error) { start(changed_test_command: "ruby test.rb") }
    assert_match(/changed_test_command/, error.message)
  end

  private def run_timeout_then_resume(secret:, changed_test_command:)
    run, runner = start(changed_test_command: changed_test_command), Giraffe::Runners::Scripted.new(timeout_script(secret))
    assert_raises(Giraffe::CommandLimit) { execute(run, data: runner) }
    resumed = Giraffe::Run.load(run.path)
    execute(resumed, data: runner)
    [resumed, runner]
  end

  private def timeout_script(secret)
    timed_out = lambda do |request|
      write_partial_edits(request[:cwd])
      raise Giraffe::CommandLimit, "claude timed out after 900s (key #{secret})"
    end
    script.merge("build" => [timed_out, script["build"].first])
  end

  private def write_partial_edits(cwd)
    File.write(File.join(cwd, "app.rb"), "puts 'partial'\n")
    File.write(File.join(cwd, "wip.txt"), "draft\n")
  end

  private def assert_timeout_recorded(run, secret:)
    assert_equal "draft_pr", run.state["status"]
    entry = run.state.dig("runtime", "interruptions").values.first
    assert_equal ["resolved", "kept", "timeout", 900], entry.values_at("status", "action", "reason", "timeout_seconds")
    assert_includes entry["detail"], "[REDACTED]"
    refute_includes entry["detail"], secret
  end

  private def assert_retry_prompt(runner, secret:, changed_test_command:)
    retry_call = runner.calls.select { |call| call[:step] == "build" }.last
    inputs = build_inputs(retry_call)
    assert_equal changed_test_command, inputs.dig("repo_checks", "changed_test_command")
    assert_retry_context(inputs.fetch("interrupted_edits"), prompt: retry_call[:prompt], secret: secret)
  end

  private def assert_retry_context(context, prompt:, secret:)
    assert_equal ["timeout", 900, ["app.rb"], ["wip.txt"]], context.values_at("reason", "timeout_seconds", "modified_paths", "untracked_paths")
    assert_includes context["guidance"], "changed_test_command"
    refute_includes prompt, secret
  end
end
