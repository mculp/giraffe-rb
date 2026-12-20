# frozen_string_literal: true

require "digest"
require "json"
require_relative "build_interruptions"
require_relative "call_ledger"
require_relative "park_runtime"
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

    def initialize(run, runner:, git: Git.new, ledger: CallLedger.new(run), guard: nil)
      @run, @runner, @git, @ledger, @run_guard = run, runner, git, ledger, guard
      @options, @refuse_questions, @park_note = nil, nil, nil
    end

    # Returns the output, or with a block, what the block returns after saving or refusing it. A refused
    # output from a fresh call is asked for once more with the refusal reason before pausing; a kept
    # output that fails validation is refused without paying again.
    def call(request, refuse_questions: nil, &accept)
      @refuse_questions = refuse_questions
      key = request.key(head: git.head(Config::RepoLocation.git_root_for(request.cwd, subdir: run.config["repo_subdir"])), answers: run.state["answers"], grant: granted_turns(request))
      kept = ledger.output(key)
      return deliver({"output" => kept, "reservation" => ledger.reservation(key)}, request: request, key: key, &accept) if kept
      deliver_or_retry(paid_call(request, key: key), request: request, key: key, &accept)
    end

    def begin_attempt(attempt, options: {}, guard: nil)
      @options, @run_guard = options, guard || run_guard || RunGuard.new(run, ledger: ledger)
      ledger.retire_outcomes(attempt)
      ledger.interrupt_unsettled(attempt)
    end

    def finish_attempt(node, extra: {}) = ledger.finish_attempt(node, extra: extra)

    # The runtime to save in the write that parks the run, so a pause is one revision and not two.
    def park_runtime = ParkRuntime.new(runtime: run.state.fetch("runtime"), guard: active_guard, note: @park_note).call

    # While the block runs, a park also saves what the note returns for the runtime it is handed.
    def noting_park(note)
      @park_note = note
      yield
    ensure
      @park_note = nil
    end

    private

    attr_reader :run, :runner, :git, :ledger, :options, :run_guard, :refuse_questions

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
      limit = budget
      task = request.for_runner(prompt: prompt(request, refusal: ledger.refusal(key)), budget: limit).with(model: options&.dig("model"), profile: tool_profile(request))
      task = task.with(max_turns: effective_turns(granted_turns(request))) if granted_turns(request)
      guarded(request) { billed(key, request: request, limit: limit, model: runner.model_for(task)) { runner.call(task) } }
    end

    def active_guard = run_guard.nil? ? RunGuard.new(run, ledger: ledger) : run_guard

    # A writer in one of config["shell_roles"] gets a shell, in Claude Code's sandbox.
    def tool_profile(request)
      return Runners::ToolProfile::NONE unless request.writable && Array(run.config["shell_roles"]).include?(request.role)
      Sandbox::ClaudeShell.new(run.config).profile(request.cwd)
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
    def billed(key, request:, limit:, model:)
      reservation = ledger.reserve(key, request: request, limit: limit, model: model)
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
    rescue RefusableOutput, PrGraph::ContentError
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

    def park_on_questions!(output, request:, key:)
      return if output.fetch("questions").empty?
      run.update(status: "waiting_for_answers", questions: request.questions(output: output, key: key), runtime: park_runtime)
      raise Parked, "waiting for a person's answer"
    end
  end
end
