# frozen_string_literal: true

require "digest"
require "json"
require_relative "build_interruptions"
require_relative "call_ledger"
require_relative "model/parking"
require_relative "config/repo_location"
require_relative "schema"
require_relative "git"
require_relative "run_guard"
require_relative "runners/task"
require_relative "sandbox/claude_shell"
require_relative "model/request"
require_relative "../../scripts/event_log"

module Giraffe
  # Fresh calls with durable results. Reservations count against the budget even if a process dies
  # before receiving its bill. Losing a result cannot silently reset the run's spend.
  class Model
    ROOT = File.expand_path("../..", __dir__)
    MAX_TURNS = 200

    include Parking

    def initialize(run, runner:, git: Git.new, guard: nil)
      @run, @runner, @git, @ledger, @run_guard = run, runner, git, CallLedger.new(run), guard
      @options, @refuse_questions, @park_note = nil, nil, nil
    end

    # Returns the output, or with a block, what the block returns after saving or refusing it. A refused
    # output from a fresh call is asked for once more with the refusal reason before pausing; a kept
    # output that fails validation is refused without paying again.
    def call(request, refuse_questions: nil, retry_refused: true, &accept)
      @refuse_questions, @retry_refused, @paid_calls = refuse_questions, retry_refused, 0
      key = request.key(head: git.head(Config::RepoLocation.git_root_for(request.cwd, subdir: run.config["repo_subdir"])), answers: run.state["answers"], grant: granted_turns(request))
      kept = ledger.output(key)
      return deliver({"output" => kept, "reservation" => ledger.reservation(key)}, request: request, key: key, &accept) if kept
      deliver_or_retry(paid_call(request, key: key), request: request, key: key, &accept)
    end

    # How many paid calls the latest call made: none when a kept output was replayed.
    attr_reader :paid_calls

    def begin_attempt(attempt, options: {}, guard: nil)
      @options, @run_guard = options, guard || run_guard || RunGuard.new(run, ledger: ledger)
      ledger.retire_outcomes(attempt)
      ledger.interrupt_unsettled(attempt)
    end

    def finish_attempt(node, extra: {}) = ledger.finish_attempt(node, extra: extra)

    private

    attr_reader :run, :runner, :git, :ledger, :options, :run_guard, :refuse_questions, :park_note, :retry_refused

    def prompt(request, refusal:)
      profiles = run.config["profiles"].fetch("instructions", []) + run.config["profiles"].fetch(request.role, [])
      request.instructions + "\n\n" + JSON.generate({
        "preferences_and_skills" => profiles, "inputs" => request.inputs, "human_answers" => run.state["answers"],
        "workflow_instructions" => options&.dig("prompt"), "previous_output_refused_because" => refusal}.compact)
    end

    def budget
      available = run.config["run_budget_usd"] - ledger.spent
      raise Error, "run budget exhausted; unresolved calls retain their reserved cost" unless available > 0.001
      [options&.dig("budget"), run.config["call_budget_usd"], available].compact.min
    end

    def paid_call(request, key:)
      active_guard.check_call!(role: request.role)
      task = request.for_runner(prompt: prompt(request, refusal: ledger.refusal(key)), budget: budget).with(model: options&.dig("model"), profile: tool_profile(request))
      task = task.with(max_turns: effective_turns(granted_turns(request))) if granted_turns(request)
      selection = runner.respond_to?(:selection_for) ? runner.selection_for(task) : {model: runner.model_for(task)}
      guarded(request) { billed(key, request: request, limit: task.budget_usd, selection: selection) { runner.call(task) } }
    end

    def active_guard = run_guard.nil? ? RunGuard.new(run, ledger: ledger) : run_guard

    # A writer in one of config["shell_roles"] gets a shell, in Claude Code's sandbox.
    def tool_profile(request)
      shell = request.writable && Array(run.config["shell_roles"]).include?(request.role)
      profile = shell ? Sandbox::ClaudeShell.new(run.config).profile(request.cwd) : Runners::ToolProfile::NONE
      options&.key?("effort") ? Runners::ToolProfile.new(**profile.to_h, effort: options["effort"]) : profile
    end

    # Extra turns recorded for this writable unit, read from run state; the pinned config and earlier calls stay as they were.
    def granted_turns(request)
      return unless request.writable
      grant = run.state.dig("runtime", BuildInterruptions::TURN_GRANTS, request.batch_key)
      grant&.fetch("amount")
    end

    def effective_turns(extra) = [Integer(run.config["max_turns"]) + extra, MAX_TURNS].min

    def guarded(request)
      repo = Config::RepoLocation.git_root_for(request.cwd, subdir: run.config["repo_subdir"])
      before = request.writable ? git.writer_state(repo) : git.fingerprint(repo)
      yield.tap { guard_repository!(request, repo: repo, before: before) }
    end

    # Billed before its result is judged: a refused result still cost what it reported.
    def billed(key, request:, limit:, selection:)
      reservation = ledger.reserve(key, **selection, request: request, limit: limit).tap { @paid_calls = paid_calls + 1 }
      bill_result(reservation, result: yield)
    rescue Error => error
      ledger.stopped(reservation, error: error) if reservation
      raise
    end

    def bill_result(reservation, result:)
      ledger.finished(reservation, usage: result.fetch("usage"))
      result.merge("reservation" => reservation)
    end

    def guard_repository!(request, repo:, before:)
      return git.unchanged!(repo, before: before) unless request.writable
      after = git.writer_state(repo)
      changed = before.keys.reject { |key| before[key] == after[key] }
      raise Error, "writer changed git state outside the harness (#{changed.join(', ')}); its batch is refused" if changed.any?
    end

    def deliver_or_retry(call, request:, key:, &accept)
      deliver(call, request: request, key: key, &accept)
    rescue RefusableOutput, PrGraph::ContentError => error
      redeliver(error, request: request, key: key, &accept)
    end

    # The one extra paid call, unless the caller opted out with retry_refused: false.
    def redeliver(error, request:, key:, &accept)
      raise error unless retry_refused
      run.check_cancelled!
      deliver(paid_call(request, key: key), request: request, key: key, &accept)
    end

    def deliver(call, request:, key:, &accept)
      output, reservation = call.fetch_values("output", "reservation")
      accept_output(output, request: request, key: key, reservation: reservation, &accept)
    rescue RefusableOutput, PrGraph::ContentError => error
      ledger.refuse(key, request: request, reason: error.message, reservation: reservation)
      raise
    end

    def accept_output(output, request:, key:, reservation:)
      Schema.validate!(output, schema: request.schema)
      raise InvalidOutput, refuse_questions if refuse_questions && output.fetch("questions").any?
      ledger.keep(key, request: request, output: output, reservation: reservation) unless ledger.output(key)
      park_on_questions!(output, request: request, key: key)
      block_given? ? yield(output) : output
    end
  end
end
