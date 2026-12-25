# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/runners/claude"
require_relative "../lib/giraffe/runners/task"
require_relative "support/core_claude_fixture"

class RunnerTest < Minitest::Test
  include CoreClaudeFixture

  def test_cli_flags_remove_unneeded_capabilities_and_keep_prompt_on_stdin
    result = call(success)
    assert_equal({"answer" => "ok"}, result["output"])
    assert_safe_cli_request(command.requests.last)
  end

  private def assert_safe_cli_request(request)
    argv, options = request
    assert_cli_permissions(argv: argv)
    assert_cli_schema_and_limits(argv: argv)
    assert_stdin_and_clean_environment(options: options)
  end

  private def assert_cli_permissions(argv:)
    tools = argv[argv.index("--tools") + 1].split(",")
    assert_empty tools & %w[Bash Edit Write Agent Task WebFetch WebSearch]
    assert_equal "dontAsk", argv[argv.index("--permission-mode") + 1]
    assert_equal "", argv[argv.index("--setting-sources") + 1]
    assert_includes argv, "--strict-mcp-config"
  end

  private def assert_cli_schema_and_limits(argv:)
    assert_includes argv, "--disable-slash-commands"
    assert_includes argv, "--json-schema"
    assert_equal "1.5", argv[argv.index("--max-budget-usd") + 1]
    refute_includes argv, "private prompt"
  end

  private def assert_stdin_and_clean_environment(options:)
    assert_equal "private prompt", options[:input]
    assert options[:clean_env]
    refute options[:env].key?("GH_TOKEN")
    refute options[:env].key?("LINEAR_API_KEY")
  end

  def test_claude_passes_reported_token_counts_on_success_and_failure
    tokens = {"input_tokens" => 17, "output_tokens" => 8, "cache_read_input_tokens" => 42, "cache_creation_input_tokens" => 0}
    doc = success.merge("usage" => tokens.merge("extra" => "ignored"))
    expected = {"cost_usd" => 0.12, "turns" => 2}.merge(tokens)
    assert_equal expected, call(doc).fetch("usage")
    assert_max_turns_token_usage(doc: doc, expected: expected)
  end

  private def assert_max_turns_token_usage(doc:, expected:)
    error = assert_raises(Giraffe::MaxTurns) { call(doc.merge("subtype" => "error_max_turns")) }
    assert_equal expected, error.usage
  end

  def test_writer_has_scoped_edits_but_no_shell_tool
    call(success, writable: true)
    argv = command.requests.last.first
    assert_empty argv[argv.index("--tools") + 1].split(",") & %w[Bash Agent Task WebFetch WebSearch]
    assert_includes argv, "Edit(/**)"
    assert_includes argv, "Edit(/.git)"
  end

  def test_a_reader_gets_exactly_this_command_line
    assert_equal READER_ARGV, argv_after
  end

  def test_a_writer_gets_exactly_this_command_line
    assert_equal WRITER_ARGV, argv_after(writable: true)
  end

  def test_the_command_line_depends_on_the_config_and_the_task_alone
    reader = Giraffe::Runners::Task.new(step: "review", prompt: "p", schema: schema, cwd: "/work", writable: false, budget_usd: 1.5)
    assert_equal READER_ARGV, Giraffe::Runners::ClaudeArgv.new(config: config, task: reader).to_a
    assert_equal WRITER_ARGV, Giraffe::Runners::ClaudeArgv.new(config: config, task: reader.with(writable: true)).to_a
  end

  def test_a_task_that_does_not_say_it_may_write_may_not
    assert_equal false, Giraffe::Runners::Task.new(step: "review", prompt: "p", schema: schema, cwd: "/work", budget_usd: 1).writable
  end

  def test_a_call_that_does_not_say_it_may_write_only_reads
    command = FakeCommand.new(success)
    ask(Giraffe::Runners::Claude.new(config, command: command), step: "review", prompt: "p", schema: schema, cwd: Dir.pwd, budget_usd: 1)
    argv = command.requests.last.first
    assert_equal "Read,Grep,Glob", argv[argv.index("--tools") + 1]
    refute_includes argv, "Edit(/**)"
  end
end

class ClaudeTaskSettingsTest < Minitest::Test
  include CoreClaudeFixture

  def test_a_step_runs_on_the_model_the_config_names_for_it_and_otherwise_on_the_default
    named = config.merge("models" => {"review" => "opus"})
    assert_equal "opus", value_after("--model", settings: named, step: "review")
    assert_equal "sonnet", value_after("--model", settings: named, step: "audit")
    assert_equal "sonnet", value_after("--model", settings: config.merge("models" => {}), step: "review")
  end

  def test_the_budget_travels_as_its_own_text
    {1 => "1", 1.5 => "1.5", 3.0 => "3.0", 0.0505 => "0.0505", 0.1 + 0.2 => "0.30000000000000004"}.each do |budget, text|
      assert_equal text, value_after("--max-budget-usd", budget: budget)
    end
  end

  def test_the_binary_and_the_turn_limit_come_from_the_config
    settings = config.merge("claude_bin" => "/opt/claude/bin/claude", "max_turns" => 7)
    assert_equal "/opt/claude/bin/claude", argv_after(settings: settings).first
    assert_equal "7", value_after("--max-turns", settings: settings)
  end

  def test_a_task_turn_limit_overrides_the_config_without_changing_it_and_is_capped
    settings = config.merge("max_turns" => 7)
    turns = request_turn_limit(settings: settings)
    assert_requested_and_pinned_turns(turns: turns, settings: settings)
  end

  private def request_turn_limit(settings:)
    lambda do |limit|
      task = Giraffe::Runners::Task.new(step: "build", prompt: "p", schema: schema, cwd: "/work", budget_usd: 1, max_turns: limit)
      argv = Giraffe::Runners::ClaudeArgv.new(config: settings, task: task).to_a
      argv[argv.index("--max-turns") + 1]
    end
  end

  private def assert_requested_and_pinned_turns(turns:, settings:)
    assert_equal "20", turns.call(20)
    assert_equal "200", turns.call(500)
    assert_equal "7", turns.call(nil)
    assert_equal 7, settings["max_turns"]
    refute Giraffe::Runners::Task.new(step: "build", prompt: "p", schema: schema, cwd: "/work", budget_usd: 1).to_h.key?(:max_turns)
  end

  def test_the_child_runs_in_the_calls_directory_on_stdin_with_only_model_authentication
    with_env(PARENT_ENV) { call(success) }
    inherited = {"PATH" => "/usr/bin", "HOME" => "/home/giraffe", "TMPDIR" => "/tmp/giraffe", "LANG" => "en_US.UTF-8", "LC_ALL" => "en_US.UTF-8",
                 "USER" => "giraffe", "ANTHROPIC_API_KEY" => "model-key", "CLAUDE_CODE_OAUTH_TOKEN" => "model-token",
                 "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC" => "1", "CLAUDE_CODE_PROMPT_CACHE_TTL" => "5m"}
    assert_equal({cwd: Dir.pwd, env: inherited, clean_env: true, input: "private prompt", timeout: 60}, command.requests.last.last)
  end

  def test_what_the_parent_does_not_have_is_not_invented
    with_env("PATH" => "/usr/bin") { call(success) }
    assert_equal({"PATH" => "/usr/bin", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC" => "1", "CLAUDE_CODE_PROMPT_CACHE_TTL" => "5m"},
                 command.requests.last.last[:env])
  end
end

class ClaudeVersionTest < Minitest::Test
  include CoreClaudeFixture

  def test_the_version_is_asked_of_the_binary_once_from_the_calls_directory
    command = FakeCommand.new(success)
    runner = Giraffe::Runners::Claude.new(config.merge("claude_bin" => "/opt/claude/bin/claude"), command: command)
    2.times { plain(runner) }
    assert_equal [[["/opt/claude/bin/claude", "--version"], {cwd: "/work", timeout: 15}]], command.versions
    assert_equal ["/work", "/work"], command.requests.map { |_argv, options| options[:cwd] }
  end

  def test_a_version_below_the_minimum_or_unreadable_stops_the_call_and_is_asked_again
    ["2.1.311 (Claude Code)", "no version here"].each do |version|
      assert_unsupported_version_rechecked(version: version)
    end
  end

  private def assert_unsupported_version_rechecked(version:)
    command = FakeCommand.new(success, version: version)
    runner = Giraffe::Runners::Claude.new(config, command: command)
    2.times { assert_version_refused(runner) }
    assert_equal 2, command.versions.length, "a refusal is not remembered"
    assert_empty command.requests, "no call is paid for under a version that is too old"
  end

  private def assert_version_refused(runner)
    error = assert_raises(Giraffe::Error) { plain(runner) }
    assert_equal "Claude Code 2.1.312 or newer is required", error.message
  end

  def test_the_minimum_version_and_newer_ones_are_accepted
    ["2.1.312", "2.1.313 (Claude Code)", "2.2.0", "10.0.0"].each do |version|
      command = FakeCommand.new(success, version: version)
      plain(Giraffe::Runners::Claude.new(config, command: command))
      assert_equal 1, command.requests.length, version
    end
  end
end

class ClaudeOutputTest < Minitest::Test
  include CoreClaudeFixture

  def test_success_is_the_unwrapped_output_and_what_it_cost_and_nothing_else
    assert_equal({"output" => {"answer" => "ok"}, "usage" => {"cost_usd" => 0.12, "turns" => 2}}, call(success))
  end

  def test_success_without_structured_output_is_failure_even_at_exit_zero
    error = assert_raises(Giraffe::Error) { call(success.reject { |key, _| key == "structured_output" }) }
    assert_in_delta 0.12, error.usage["cost_usd"]
  end

  def test_verbose_output_is_read_from_its_result_event
    events = [{"type" => "system", "subtype" => "init"}, {"type" => "assistant"}, success]
    assert_equal call(success), call(events)
    assert_nil assert_raises(Giraffe::InvalidOutput) { call(events.first(2)) }.usage
  end

  def test_structured_output_returns_with_its_usage_for_the_caller_to_judge
    result = call(success.merge("structured_output" => {"output" => {"answer" => 42}}))
    assert_equal({"answer" => 42}, result["output"])
    assert_in_delta 0.12, result["usage"]["cost_usd"]
  end

  def test_every_role_schema_is_sent_with_a_top_level_the_api_accepts
    Dir[File.expand_path("../schemas/*.json", __dir__)].each do |path|
      role_schema, sent = sent_schema_for(path: path)
      assert_api_envelope(sent: sent, path: path, role_schema: role_schema)
    end
  end

  private def sent_schema_for(path:)
    role_schema = JSON.parse(File.read(path))
    command = FakeCommand.new(success)
    ask(Giraffe::Runners::Claude.new(config, command: command), step: "review", prompt: "p", schema: role_schema, cwd: Dir.pwd, budget_usd: 1)
    argv = command.requests.last.first
    [role_schema, JSON.parse(argv[argv.index("--json-schema") + 1])]
  end

  private def assert_api_envelope(sent:, path:, role_schema:)
    assert_equal "object", sent["type"], path
    assert_empty sent.keys & %w[oneOf anyOf allOf], path
    assert_equal role_schema, sent.dig("properties", "output"), path
  end

  def test_plan_schema_offers_only_the_evidence_roles_the_contract_accepts
    root = File.expand_path("..", __dir__)
    contract = JSON.parse(File.read(File.join(root, "references/outcome-contract-v1.json"))).fetch("implementation_plan")
    plan = JSON.parse(File.read(File.join(root, "schemas/plan.json"))).fetch("oneOf").last
    evidence = plan.dig("properties", "implementation_plan", "properties", "steps", "items", "properties", "evidence", "items", "oneOf")
    assert_equal contract.fetch("roles") - ["gap"], evidence.first.dig("properties", "role", "enum")
  end
end

class ClaudeFailureTest < Minitest::Test
  include CoreClaudeFixture

  def test_a_failed_call_says_why_in_claudes_own_words
    error = assert_raises(Giraffe::Error) { call(success.merge("is_error" => true, "result" => "You've hit your 5-hour limit")) }
    assert_includes error.message, "5-hour limit"
  end

  def test_a_failure_names_the_step_and_what_the_call_reported_spending
    error = assert_raises(Giraffe::Error) { call(success.merge("is_error" => true, "result" => "usage limit reached"), step: "audit") }
    assert_equal "Claude audit did not return a successful structured result: usage limit reached", error.message
    assert_equal({"cost_usd" => 0.12, "turns" => 2}, error.usage)
  end

  def test_a_failure_that_reported_nothing_spent_nothing
    error = assert_raises(Giraffe::Error) { call({"type" => "result", "subtype" => "error_during_execution"}) }
    assert_equal({"cost_usd" => 0.0, "turns" => 0}, error.usage)
  end

  def test_only_a_turn_limit_stop_raises_the_max_turns_error
    assert_raises(Giraffe::MaxTurns) { call(success.merge("subtype" => "error_max_turns")) }
    assert_equal Giraffe::Error, assert_raises(Giraffe::Error) { call({"type" => "result", "subtype" => "error_during_execution"}) }.class
  end

  def test_the_reason_falls_back_from_the_result_to_the_subtype_to_the_exit_status
    assert_match(/: error_max_turns\z/, assert_raises(Giraffe::Error) { call(success.merge("subtype" => "error_max_turns")) }.message)
    assert_match(/: success\z/, assert_raises(Giraffe::Error) { call(success, status: 1) }.message, "a nonzero exit fails a document that looks fine")
    assert_match(/: 7\z/, assert_raises(Giraffe::Error) { call({"type" => "result"}, status: 7) }.message)
  end

  def test_the_reason_is_stripped_and_cut_to_its_last_thousand_characters
    long = assert_raises(Giraffe::Error) { call(success.merge("is_error" => true, "result" => "#{'x' * 1_200}END")) }
    assert_equal "#{'x' * 997}END", long.message.delete_prefix("Claude review did not return a successful structured result: ")
    padded = assert_raises(Giraffe::Error) { call(success.merge("is_error" => true, "result" => "  padded\n")) }
    assert_match(/: padded\z/, padded.message)
  end

  def test_output_that_does_not_carry_the_envelope_is_a_failure
    [{"answer" => "ok"}, "text", nil].each do |structured|
      error = assert_raises(Giraffe::Error) { call(success.merge("structured_output" => structured)) }
      assert_match(/did not return a successful structured result/, error.message)
    end
  end

  def test_malformed_json_and_error_result_are_refused
    assert_raises(Giraffe::InvalidOutput) { call("not json") }
    assert_raises(Giraffe::Error) { call(success.merge("subtype" => "error_max_turns")) }
  end

  def test_malformed_json_says_so
    ["not json", ""].each do |stdout|
      assert_equal "Claude returned malformed JSON", assert_raises(Giraffe::InvalidOutput) { call(stdout) }.message
    end
  end
end

class ClaudeHardeningTest < Minitest::Test
  include CoreClaudeFixture

  def test_ndjson_verbose_stream_extracts_final_result_event
    stream = [JSON.generate("type" => "system", "subtype" => "init"), JSON.generate(success)].join("\n")
    assert_equal call(success), call(stream)
  end

  def test_non_hash_json_scalars_are_refused_as_malformed_json
    %w[null 123 "ok" true].each do |scalar|
      assert_equal "Claude returned malformed JSON", assert_raises(Giraffe::InvalidOutput) { call(scalar) }.message
    end
  end

  def test_nonzero_exit_with_rate_limit_stderr_raises_error_instead_of_invalid_output
    error = assert_raises(Giraffe::Error) { call("", status: 1, stderr: "HTTP 429: rate limit exceeded") }
    assert_equal Giraffe::Error, error.class
    assert_includes error.message, "rate limit exceeded"
  end

  def test_blank_result_falls_back_to_stderr_and_null_usage_defaults_to_zero
    doc = {"type" => "result", "subtype" => "error_during_execution", "is_error" => true, "result" => "  ", "total_cost_usd" => nil, "num_turns" => nil}
    error = assert_raises(Giraffe::Error) { call(doc, status: 1, stderr: "5-hour usage limit reached") }
    assert_includes error.message, "5-hour usage limit reached"
    assert_equal({"cost_usd" => 0.0, "turns" => 0}, error.usage)
  end

  # What claude 2.1.354 prints on every call that may use a shell, whatever the call comes to.
  SCRUB_WARNING = "⚠ Permission mode forced to default — CLAUDE_CODE_SUBPROCESS_ENV_SCRUB is set\n"

  def test_a_permission_warning_on_stderr_does_not_hide_a_budget_or_turn_stop
    %w[error_max_budget_usd error_max_turns error_max_structured_output_retries].each do |subtype|
      assert_equal "Claude review did not return a successful structured result: #{subtype}", failure(subtype, stderr: SCRUB_WARNING).message
    end
    assert_instance_of Giraffe::MaxTurns, failure("error_max_turns", stderr: SCRUB_WARNING)
  end

  def test_claudes_own_result_comes_before_the_subtype
    assert_match(/: Reached the limit\z/, failure("error_max_budget_usd", stderr: SCRUB_WARNING, result: "Reached the limit").message)
  end

  def test_a_generic_subtype_keeps_what_stderr_says_without_the_warning
    message = failure("error_during_execution", stderr: "#{SCRUB_WARNING}#{'x' * 600} connection reset").message
    assert_match(/: error_during_execution \(stderr: x{483} connection reset\)\z/, message)
    assert_match(/: error_during_execution\z/, failure("error_during_execution", stderr: SCRUB_WARNING).message)
    assert_match(/: connection reset\z/, failure(nil, stderr: "connection reset").message)
  end

  def test_a_secret_on_stderr_is_redacted
    message = failure("error_during_execution", stderr: "bad key ghp_#{'a' * 36}").message
    assert_includes message, "[REDACTED]"
    refute_includes message, "ghp_"
  end

  private def failure(subtype, stderr:, **fields)
    doc = {"type" => "result", "subtype" => subtype, "is_error" => true, "total_cost_usd" => 2.01, "num_turns" => 9}.merge(fields.transform_keys(&:to_s)).compact
    assert_raises(Giraffe::Error) { call(doc, status: 1, stderr: stderr) }
  end

  def test_verbose_array_rate_limit_failure_preserves_message_and_usage
    events = [{"type" => "system"}, success.merge("is_error" => true, "result" => "Rate limit reached")]
    error = assert_raises(Giraffe::Error) { call(events, status: 1) }
    assert_includes error.message, "Rate limit reached"
    assert_equal({"cost_usd" => 0.12, "turns" => 2}, error.usage)
  end
end
