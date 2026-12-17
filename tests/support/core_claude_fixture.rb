# frozen_string_literal: true

module CoreClaudeFixture
  private attr_reader :command

  class FakeCommand
    private attr_reader :document, :status, :version, :stderr

    attr_reader :requests, :versions
    def initialize(document, status: 0, version: "2.1.312 (Claude Code)", stderr: "")
      @document, @status, @version, @stderr, @requests, @versions = document, status, version, stderr, [], []
    end
    def run!(argv, **options)
      versions << [argv, options]
      version
    end
    def capture(argv, **options)
      requests << [argv, options]
      {"status" => status, "stdout" => document.is_a?(String) ? document : JSON.generate(document), "stderr" => stderr}
    end
  end

  # What the test schema becomes on the way to the API: its shape one level down, in this key order.
  ENVELOPED_SCHEMA = '{"type":"object","properties":{"output":{"type":"object","required":["answer"],"properties":{"answer":{"type":"string"}},"additionalProperties":false}},"required":["output"],"additionalProperties":false}'
  # The whole command line of a call that may only read, and of one that may write. Nothing else gets through.
  READER_ARGV = ["claude", "-p", "--output-format", "json", "--json-schema", ENVELOPED_SCHEMA,
                 "--setting-sources", "", "--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}',
                 "--permission-mode", "dontAsk", "--tools", "Read,Grep,Glob", "--allowedTools", "Read", "Grep", "Glob",
                 "--disallowedTools", "Bash", "Agent", "Task", "WebFetch", "WebSearch", "mcp__*",
                 "Edit(/**/.git/**)", "Edit(/.git)", "Edit(/**/.claude/**)", "Edit(/**/.cursor/**)",
                 "Edit(/**/.env*)", "Edit(/**/AGENTS.md)", "Edit(/**/CLAUDE.md)",
                 "--disable-slash-commands", "--no-session-persistence", "--max-turns", "10",
                 "--max-budget-usd", "1.5", "--model", "sonnet"].freeze
  WRITER_ARGV = ["claude", "-p", "--output-format", "json", "--json-schema", ENVELOPED_SCHEMA,
                 "--setting-sources", "", "--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}',
                 "--permission-mode", "dontAsk", "--tools", "Read,Grep,Glob,Edit,Write", "--allowedTools", "Read", "Grep", "Glob", "Edit(/**)",
                 "--disallowedTools", "Bash", "Agent", "Task", "WebFetch", "WebSearch", "mcp__*",
                 "Edit(/**/.git/**)", "Edit(/.git)", "Edit(/**/.claude/**)", "Edit(/**/.cursor/**)",
                 "Edit(/**/.env*)", "Edit(/**/AGENTS.md)", "Edit(/**/CLAUDE.md)",
                 "--disable-slash-commands", "--no-session-persistence", "--max-turns", "10",
                 "--max-budget-usd", "1.5", "--model", "sonnet"].freeze
  # A parent environment holding both what a call may inherit and what it may not.
  PARENT_ENV = {"PATH" => "/usr/bin", "HOME" => "/home/giraffe", "TMPDIR" => "/tmp/giraffe", "LANG" => "en_US.UTF-8", "LC_ALL" => "en_US.UTF-8",
                "USER" => "giraffe", "ANTHROPIC_API_KEY" => "model-key", "CLAUDE_CODE_OAUTH_TOKEN" => "model-token",
                "GH_TOKEN" => "never", "LINEAR_API_KEY" => "never", "SHELL" => "/bin/zsh", "GEM_HOME" => "/gems"}.freeze

  private

  def schema = {"type" => "object", "required" => ["answer"], "properties" => {"answer" => {"type" => "string"}}, "additionalProperties" => false}
  def config = {"claude_bin" => "claude", "max_turns" => 10, "call_timeout" => 60, "model" => "sonnet"}
  # Hands a runner a request the way Model does.
  def ask(runner, **request) = runner.call(Giraffe::Runners::Task.new(**request))
  def call(document, status: 0, settings: config, **request)
    @command = FakeCommand.new(document, status: status, stderr: request.fetch(:stderr, ""))
    ask(Giraffe::Runners::Claude.new(settings, command: command), **call_request(request.except(:stderr)))
  end
  def call_request(request)
    {step: "review", prompt: "private prompt", schema: schema, cwd: Dir.pwd, writable: false,
     budget_usd: request.fetch(:budget, 1.5)}.merge(request.except(:budget))
  end

  # A call with nothing in it that matters, for the tests about everything around a call.
  def plain(runner) = ask(runner, step: "review", prompt: "p", schema: schema, cwd: "/work", writable: false, budget_usd: 1)
  def success = {"type" => "result", "subtype" => "success", "is_error" => false, "structured_output" => {"output" => {"answer" => "ok"}}, "total_cost_usd" => 0.12, "num_turns" => 2}
  def argv_after(**options) = (call(success, **options); command.requests.last.first)
  def value_after(flag, **options) = (argv = argv_after(**options); argv[argv.index(flag) + 1])

  def with_env(variables)
    saved = ENV.to_h
    ENV.replace(variables)
    yield
  ensure
    ENV.replace(saved)
  end
end
