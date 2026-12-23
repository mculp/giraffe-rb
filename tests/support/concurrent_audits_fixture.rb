# frozen_string_literal: true

# Runs a ticket to VERIFY with the stand-in claude command, whose log says when each audit started and ended.
module ConcurrentAuditsFixture
  # Notes where each command ran, and when.
  class WatchedChecks
    attr_reader :runs

    def initialize(checks) = (@checks, @runs = checks, [])

    def run(tree, commands:, **options)
      runs << {tree: File.realpath(tree), commands: commands, at: Process.clock_gettime(Process::CLOCK_MONOTONIC)}
      checks.run(tree, commands: commands, **options)
    end

    private

    attr_reader :checks
  end

  private

  attr_reader :checks, :latest

  # The block is handed the run once both audits are under way.
  def verify(order, audit: audit_response, **overrides, &during)
    write_script(order, audit: audit)
    settings = {runner: "claude", claude_bin: claude_bin, workflow: {"finish" => "VERIFY"}, max_build_attempts: 1}
    @latest = start_with_spec(**settings, **overrides)
    @checks = WatchedChecks.new(Giraffe::Checks.new(latest.config, command: command))
    watching(during) { harness_run }
  end

  # A red VERIFY goes back to BUILD, which these runs allow only once.
  def harness_run
    Giraffe::Harness.new(latest, github: github, checks: checks).run
    latest
  rescue Giraffe::RunLimitExceeded
    latest
  end

  def watching(during)
    watcher = Thread.new { during && await_audits && during.call(latest) }
    yield
  ensure
    watcher.kill.join
  end

  def await_audits
    sleep 0.02 until %w[audit spec_audit].all? { |role| events.any? { |row| row["role"] == role } }
    true
  end

  # The same ticket and answers with the scripted runner, which makes its calls in turn.
  def in_turn
    start_with_spec(workflow: {"finish" => "VERIFY"}).tap do |run|
      execute(run, data: replies(audit_response))
    end
  end

  def write_script(order, audit:)
    data = replies(audit).to_h { |role, entries| [role, entries.map { |entry| entry.merge(order.fetch(role, {})) }] }
    FileUtils.rm_f(File.join(tmp, "calls.jsonl"))
    File.write(File.join(tmp, "script.json"), JSON.generate(data))
  end

  def replies(audit)
    data = script.merge("audit" => [audit], "spec_audit" => [audit_of("test/x_test.rb:1")])
    data["build"][0]["writes"]["test/x_test.rb"] = pinning_spec
    data.transform_values { |entries| entries.map { |entry| entry.key?("output") ? entry : {"output" => entry} } }
  end

  def claude_bin
    File.join(tmp, "claude").tap do |path|
      File.write(path, "#!/bin/sh\nexec '#{RbConfig.ruby}' --disable-gems '#{File.join(__dir__, 'fake_claude.rb')}' '#{tmp}' \"$@\"\n")
      File.chmod(0o755, path)
    end
  end

  def unmet = ruled("unmet")

  def ruled(verdict)
    rows = audit_response["clauses"].drop(1).unshift({"clause_id" => clauses[0], "verdict" => verdict, "reason" => "The greeting is still hello"})
    audit_response.merge("clauses" => rows)
  end

  def events
    path = File.join(tmp, "calls.jsonl")
    File.exist?(path) ? File.readlines(path).map { |line| JSON.parse(line) } : []
  end

  def at(role, event:) = events.find { |row| row.values_at("role", "event") == [role, event] }.fetch("at")
  def mutation_runs = checks.runs.select { |row| row[:tree].include?("giraffe-proof-") }
  def worktree_of(run) = File.realpath(File.join(run.directory, "worktree"))
  def reloaded = Giraffe::Run.load(latest.path)
  def calls(run, role:) = Giraffe::CallLedger.new(run).entries.values.select { |call| call["role"] == role && call.key?("charge") }
end
