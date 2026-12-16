# frozen_string_literal: true

require_relative "run"
require_relative "git"
require_relative "checks"
require_relative "model"
require_relative "mutation_runner"
require_relative "screen_checks"
require_relative "runners"
require_relative "services"
require_relative "review_app"
require_relative "../../scripts/github_feedback"
require_relative "step_context"
require_relative "replay"
require_relative "steps"
require_relative "workflows/schedule"

module Giraffe
  # The graph owns transitions from intake through delivery. The harness executes each admitted step.
  class Harness
    Steps.mixins.each { |mixin| include mixin }
    ORDER = Workflows::Contract.stages("DONE")

    # github and feedback are what the steps and DONE's gates read the pull request, CI and review feedback with, so
    # they are given to the run's coordinator as well. review_app deploys and seeds; by default it is the repository's
    # review_app_command, if it names one.
    def initialize(run, runner: nil, **given)
      @run, @runner = run, runner
      @command = Command.new(cancelled: -> { run.cancel_requested? })
      @git = Git.new(command: @command, checkout_hooks: run.config["checkout_hooks"])
      @checks, @github, @feedback, @review_app = adapters(given)
      run.adapters = {pr_ci_adapter: @github, feedback_adapter: @feedback}
    end

    def run(expected_revision: nil, &ready)
      @run.lock(expected_revision: expected_revision) do
        ready&.call
        execute
      end
      @run.state
    end

    private

    # What the steps read and do outside the harness, as given or the real ones: checks:, github:, feedback:, review_app:.
    def adapters(given)
      argv = @run.config["review_app_command"]
      [given[:checks] || Checks.new(@run.config, command: @command), given[:github] || PrGraph::GitHubPrCi.new,
       given[:feedback] || PrGraph::GitHubFeedback.new, given[:review_app] || (argv && Giraffe::ReviewApp.new(argv, command: @command))]
    end

    def execute
      return @run.state if Workflows::Contract::GOALS.value?(@run.state["status"]) || @run.state["questions"].any?
      attempt_steps
      @run.sync
      @run.state
    end

    # Runner setup can block or fail. It belongs inside the writer lease and
    # uses the reloaded script position, including on a resumed attempt.
    def prepare_services
      @model = Model.new(@run, @runner || Runners.for(@run, command: @command), git: @git)
      @services = Services.new(git: @git, checks: @checks, github: @github, model: @model, feedback: @feedback, review_app: @review_app)
      @schedule = Workflows::Schedule.new(@run, @services)
    end

    def begin_run
      @run.check_cancelled!
      @run.sync if @run.state["status"] == "queued"
      @run.update(status: "running", error: nil)
      prepare_services
    end

    def attempt_steps
      begin_run
      run_workflow
    rescue StandardError => error
      # A parked attempt already recorded its questions. Leave it open.
      record_stop(error) unless error.is_a?(Parked)
    end

    def record_stop(error)
      return @run.update(status: "cancelled", error: error.message) if error.is_a?(Cancelled)
      @run.update(status: "paused", **RunAnswer.stop_fields(@run, error))
      @run.sync
      raise error
    end

    def run_workflow
      loop do
        return @schedule.finish if advance == :finished
      end
    end

    def advance
      projection = replayed_projection
      return :finished if @schedule.finished?(projection)
      perform_attempt(@schedule.next_attempt(projection))
    rescue PrGraph::Coordinator::DeliveryGateChanged => error
      perform_attempt(@schedule.refresh_delivery(error.gate))
    end

    def perform_attempt(attempt)
      return unless attempt
      perform(attempt.fetch("node"), attempt.fetch("attempt_id"))
      checkpoint("last_step", attempt.fetch("node"))
      @run.sync
    end

    def checkpoint(key, value) = @run.checkpoint(key, value)
    def worktree = File.join(@run.directory, "worktree")

    # A node with a step object is done by it. The mixins are not steps yet, so any other node runs as its own method,
    # which reads @node and @attempt and calls the helpers below, until the last of them is gone.
    def perform(node, attempt)
      @node, @attempt = node, attempt
      @context = StepContext.new(@run, @services, node, attempt)
      @model.begin_attempt(attempt, @schedule.options(node))
      (Steps.for(node) || legacy_step(node)).call(@context)
    end

    def legacy_step(node) = ->(_context) { send("step_#{node.downcase}") }

    # What the mixins call. The step that is running has its context answer them.
    def ac_audit_contract = @context.ac_audit_contract
    def runtime = @context.runtime
    def base_sha = @context.base_sha
    def clause_ids = @context.clause_ids
    def artifact(family) = @context.artifact(family)
    def attempted_artifact(family) = @context.attempted_artifact(family)
    def ask_a_person(id, text) = @context.ask_a_person(id, text)
    def read_only_checks(...) = @context.read_only_checks(...)
    def put(...) = @context.put(...)
    def finish(...) = @context.finish(...)
    def ask(...) = @context.ask(...)

    # The graph after finishing any result a crash left half recorded.
    def replayed_projection
      @run.reload!.check_cancelled!
      projection = replay_pending(@run.coordinator.resume(offline: true))
      projection["open_attempts"].empty? ? @run.coordinator.check(offline: true) : projection
    end

    def replay_pending(projection)
      partial = projection.dig("recovery", "partial_results")
      partial.each { |result| replay(result) }
      partial.empty? ? projection : @run.coordinator.resume(offline: true)
    end

    def replay(result) = Replay.new(@run, @services).call(result)
  end
end
