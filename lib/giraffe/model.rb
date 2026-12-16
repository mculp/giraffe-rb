# frozen_string_literal: true

require "digest"
require "json"
require_relative "build_interruptions"
require_relative "call_ledger"
require_relative "schema"
require_relative "git"
require_relative "runners/task"
require_relative "../../scripts/event_log"

module Giraffe
  # Fresh calls with durable results. Reservations count against the budget even if a process dies
  # before receiving its bill. Losing a result cannot silently reset the run's spend.
  class Model
    ROOT = File.expand_path("../..", __dir__)
    # What a writer may not change, unlike its working tree.
    IDENTITY = %w[head branch common_git_dir origin push_origin].freeze
    MAX_TURNS = 200

    # One question for a model: which role, in which attempt and unit of work, about what, and where it may look.
    Request = Data.define(:role, :attempt, :unit, :inputs, :cwd, :writable) do
      def schema = JSON.parse(File.read(File.join(ROOT, "schemas", "#{role}.json"), encoding: Encoding::UTF_8)).tap { |schema| Schema.check!(schema) }
      def instructions = File.read(File.join(ROOT, "prompts", "#{role}.md"), encoding: Encoding::UTF_8)

      # An answer stands for this question, on this commit, given what people have answered so far.
      # A granted turn budget makes a fresh key, so a resumed writer never replays the call that ran out of turns.
      def key(head, answers, grant = nil) = Digest::SHA256.hexdigest(JSON.generate([role, attempt, unit, head, answers, *grant&.then { |turns| [{"extra_turns" => turns}] }]))

      # The batch a writable unit belongs to, as recorded in run state.
      def batch_key = "#{role}:#{attempt}:#{unit}"

      def for_runner(prompt, budget)
        Runners::Task.new(step: role, prompt: prompt, schema: schema, cwd: cwd, writable: writable, budget_usd: budget)
      end

      def questions(output, key)
        output.fetch("questions").each_with_index.map do |text, index|
          {"id" => "#{key[0, 12]}-#{index + 1}", "text" => text, "role" => role, "attempt_id" => attempt}
        end
      end
    end

    def initialize(run, runner, git: Git.new, ledger: CallLedger.new(run))
      @run, @runner, @git, @ledger = run, runner, git, ledger
    end

    # Returns the output, or with a block, what the block returns after saving or refusing it. A refused
    # output from a fresh call is asked for once more with the refusal reason before pausing; a kept
    # output that fails validation is refused without paying again.
    def call(request, &accept)
      key = request.key(@git.head(request.cwd), @run.state["answers"], granted_turns(request))
      kept = @ledger.output(key)
      return deliver({"output" => kept, "reservation" => @ledger.reservation(key)}, request, key, &accept) if kept

      deliver_or_retry(paid_call(request, key), request, key, &accept)
    end

    def begin_attempt(attempt, options = {})
      @options = options
      @ledger.retire_outcomes(attempt)
    end

    def finish_attempt(node) = @ledger.finish_attempt(node)

    private

    def prompt(request, refusal)
      profiles = @run.config["profiles"].fetch("instructions", []) + @run.config["profiles"].fetch(request.role, [])
      request.instructions + "\n\n" + JSON.generate({
        "preferences_and_skills" => profiles, "inputs" => request.inputs, "human_answers" => @run.state["answers"],
        "workflow_instructions" => @options&.dig("prompt"), "previous_output_refused_because" => refusal}.compact)
    end

    def budget
      available = @run.config["run_budget_usd"] - @ledger.spent
      raise Error, "run budget exhausted; unresolved calls retain their reserved cost" unless available > 0.001
      [@options&.dig("budget"), @run.config["call_budget_usd"], available].compact.min
    end

    def paid_call(request, key)
      limit = budget
      task = request.for_runner(prompt(request, @ledger.refusal(key)), limit).with(model: @options&.dig("model"))
      task = task.with(max_turns: effective_turns(granted_turns(request))) if granted_turns(request)
      guarded(request) { billed(key, request, limit) { @runner.call(task) } }
    end

    # Extra turns recorded for this writable unit, read from run state; the pinned config and earlier calls stay as they were.
    def granted_turns(request)
      return unless request.writable
      grant = @run.state.dig("runtime", BuildInterruptions::TURN_GRANTS, request.batch_key)
      grant&.fetch("amount")
    end

    def effective_turns(extra) = [Integer(@run.config["max_turns"]) + extra, MAX_TURNS].min

    def guarded(request)
      before = @git.fingerprint(request.cwd)
      yield.tap { guard_repository!(request, before) }
    end

    # Billed before its result is judged: a refused result still cost what it reported.
    def billed(key, request, limit)
      reservation = @ledger.reserve(key, request.role, limit, attempt: request.attempt)
      bill_result(reservation, yield)
    rescue Error => error
      @ledger.failed(reservation, error.usage) if reservation
      raise
    end

    def bill_result(reservation, result)
      @ledger.finished(reservation, result.fetch("usage"))
      result.merge("reservation" => reservation)
    end

    def guard_repository!(request, before)
      return @git.unchanged!(request.cwd, before: before) unless request.writable
      return if before.slice(*IDENTITY) == @git.fingerprint(request.cwd).slice(*IDENTITY)
      raise Error, "writer changed repository identity or committed outside the harness"
    end

    def deliver_or_retry(call, request, key, &accept)
      deliver(call, request, key, &accept)
    rescue RefusableOutput, PrGraph::ContentError
      @run.check_cancelled!
      deliver(paid_call(request, key), request, key, &accept)
    end

    def deliver(call, request, key)
      output, reservation = call.fetch_values("output", "reservation")
      keep(output, request, key, reservation)
      park_on_questions!(output, request, key)
      block_given? ? yield(output) : output
    rescue RefusableOutput, PrGraph::ContentError => error
      @ledger.refuse(key, request, error.message, reservation: reservation)
      raise
    end

    def keep(output, request, key, reservation)
      Schema.validate!(output, schema: request.schema)
      @ledger.keep(key, request, output, reservation: reservation) unless @ledger.output(key)
    end

    def park_on_questions!(output, request, key)
      return if output.fetch("questions").empty?
      @run.update(status: "waiting_for_answers", questions: request.questions(output, key))
      raise Parked, "waiting for a person's answer"
    end
  end
end
