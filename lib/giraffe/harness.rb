# frozen_string_literal: true

require_relative "run"
require_relative "run_guard"
require_relative "git"
require_relative "checks"
require_relative "model"
require_relative "mutation_runner"
require_relative "screen_checks"
require_relative "runners"
require_relative "services"
require_relative "review_app"
require_relative "pr_risk"
require_relative "context_note"
require_relative "../../scripts/github_feedback"
require_relative "step_context"
require_relative "harness_recovery"
require_relative "attempt_provenance"
require_relative "steps"
require_relative "workflows/schedule"
require_relative "worktree/hydrator"

module Giraffe
  # The graph owns transitions from intake through delivery. The harness executes each admitted step.
  class Harness
    include HarnessRecovery
    Steps.mixins.each { |mixin| include mixin }
    ORDER = Workflows::Contract.stages("DONE")

    def initialize(run, runner: nil, **given)
      @run, @current_run, @runner, @custom_guard = run, run, runner, given[:run_guard]
      @command = Command.new(cancelled: -> { run.cancel_requested? })
      @git = Git.new(command: command, checkout_hooks: run.config["checkout_hooks"], on_proof_checkout: Worktree::Hydrator.for_proof(config: run.config, command: command))
      @checks, @github, @feedback, @review_app = adapters(given)
      run.adapters = {pr_ci_adapter: github, feedback_adapter: feedback}
    end

    def run(expected_revision: nil, &ready)
      current_run.lock(expected_revision: expected_revision) do
        ready&.call
        execute
      end
      current_run.state
    end

    private

    attr_reader :current_run, :runner, :command, :git, :checks, :github, :feedback, :review_app,
                :model, :services, :schedule, :context, :run_guard, :custom_guard

    def adapters(given)
      argv, ignored = current_run.config["review_app_command"], current_run.config["ignored_checks"].to_a
      [given.fetch(:checks) { nil } || Checks.new(current_run.config, command: command),
       PrGraph::GitHub::FilteredCiAdapter.wrap(given.fetch(:github) { nil } || PrGraph::GitHubPrCi.new(ignored_checks: ignored), patterns: ignored),
       given.fetch(:feedback) { nil } || PrGraph::GitHubFeedback.new,
       given.fetch(:review_app) { nil } || (argv && Giraffe::ReviewApp.new(argv, command: command))]
    end

    def execute
      return current_run.state if Workflows::Contract::GOALS.value?(current_run.state["status"]) || current_run.state["questions"].any?
      attempt_steps
      current_run.sync
      current_run.state
    end

    def prepare_services
      @run_guard = custom_guard.nil? ? RunGuard.new(current_run) : custom_guard
      @model = Model.new(current_run, runner: runner || Runners.for(current_run, command: command), git: git, guard: run_guard)
      @services = Services.new(git: git, checks: checks, github: github, model: model, feedback: feedback, review_app: review_app)
      @schedule = Workflows::Schedule.new(run: current_run, services: services)
    end

    def begin_run
      current_run.activate!
      prepare_services
    end

    def attempt_steps
      begin_run
      run_workflow
    rescue StandardError => error
      record_stop(error) unless error.is_a?(Parked)
    end

    def record_stop(error)
      run_guard&.record_elapsed! unless error.is_a?(RunLimitExceeded)
      return current_run.update(status: "cancelled", error: error.message) if error.is_a?(Cancelled)
      current_run.update(status: "paused", **RunAnswer.stop_fields(current_run, error: error))
      current_run.sync
      raise error
    end

    def run_workflow
      loop do
        return schedule.finish if advance == :finished
      end
    end

    def advance
      projection = replayed_projection
      return :finished if schedule.finished?(projection)
      perform_attempt(next_guarded_attempt(projection))
    rescue PrGraph::Coordinator::DeliveryGateChanged => error
      perform_attempt(schedule.refresh_delivery(error.gate))
    end

    def next_guarded_attempt(projection)
      return if schedule.feedback_rechecked?(projection)
      run_guard.check_advance!(projection: projection)
      schedule.next_attempt(projection)
    end

    def perform_attempt(attempt)
      return unless attempt
      perform(attempt.fetch("node"), attempt: attempt.fetch("attempt_id"))
      model.finish_attempt(attempt.fetch("node"), extra: run_guard.elapsed_checkpoint)
      current_run.sync
    end

    def checkpoint(key, value:) = current_run.checkpoint(key, value: value)
    def worktree = File.join(current_run.directory, "worktree")

    def perform(node, attempt:)
      @node, @attempt = node, attempt
      @context = StepContext.new(run: current_run, services: services, node: node, attempt: attempt)
      model.begin_attempt(attempt, options: schedule.options(node), guard: run_guard)
      AttemptProvenance.record(current_run, node: node, attempt: attempt, settings: schedule.options(node))
      (Steps.for(node) || legacy_step(node)).call(context)
    end

    def legacy_step(node) = ->(_context) { send("step_#{node.downcase}") }

    def ac_audit_contract = context.ac_audit_contract
    def runtime = context.runtime
    def base_sha = context.base_sha
    def clause_ids = context.clause_ids
    def artifact(family) = context.artifact(family)
    def attempted_artifact(family) = context.attempted_artifact(family)
    def ask_a_person(id, text:) = context.ask_a_person(id, text: text)
    def read_only_checks(...) = context.read_only_checks(...)
    def put(...) = context.put(...)
    def finish(...) = context.finish(...)
    def ask(...) = context.ask(...)
  end
end
