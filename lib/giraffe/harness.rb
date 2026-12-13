# frozen_string_literal: true

require_relative "run"
require_relative "git"
require_relative "checks"
require_relative "model"
require_relative "mutation_runner"
require_relative "screen_checks"
require_relative "runners"
require_relative "services"
require_relative "step_context"
require_relative "steps"
require_relative "workflows/schedule"

module Giraffe
  # First vertical slice: the existing graph owns transitions through PUBLISH. Later gates remain
  # visibly incomplete. No model chooses a node, runs a check, commits or publishes.
  class Harness
    Steps.mixins.each { |mixin| include mixin }
    ORDER = Workflows::Contract::STAGES

    def initialize(run, runner: nil, checks: nil, github: nil)
      @run, @runner = run, runner
      @command = Command.new(cancelled: -> { run.cancel_requested? })
      @git = Git.new(command: @command)
      @checks = checks || Checks.new(run.config, command: @command)
      @github = github || PrGraph::GitHubPrCi.new
    end

    def run(expected_revision: nil, &ready)
      @run.lock(expected_revision: expected_revision) do
        ready&.call
        execute
      end
      @run.state
    end

    private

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
      @services = Services.new(git: @git, checks: @checks, github: @github, model: @model)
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
      @run.update(status: "paused", error: PrGraph::ContentScan.redact(error.message))
      @run.sync
      raise error
    end

    def run_workflow
      loop do
        projection = replayed_projection
        return @schedule.finish if @schedule.finished?(projection)
        perform_next(projection)
      end
    end

    def perform_next(projection)
      attempt = @schedule.next_attempt(projection)
      return unless attempt
      perform(attempt.fetch("node"), attempt.fetch("attempt_id"))
      checkpoint("last_step", attempt.fetch("node"))
      @run.sync
    end

    def state = @run.coordinator.snapshot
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
    def spec_audit_contract = @context.spec_audit_contract
    def runtime = @context.runtime
    def base_sha = @context.base_sha
    def clause_ids = @context.clause_ids
    def artifact(family) = @context.artifact(family)
    def artifact_record(family) = @context.artifact_record(family)
    def attempted_artifact(family) = @context.attempted_artifact(family)
    def ask_a_person(id, text) = @context.ask_a_person(id, text)
    def read_only_checks(...) = @context.read_only_checks(...)
    def put(...) = @context.put(...)
    def finish(...) = @context.finish(...)
    def ask(...) = @context.ask(...)

    # The graph after finishing any result a crash left half recorded.
    def replayed_projection
      @run.check_cancelled!
      projection = @run.coordinator.check(offline: true)
      partial = projection.dig("recovery", "partial_results")
      partial.each { |result| replay(result) }
      partial.empty? ? projection : @run.coordinator.check(offline: true)
    end

    def replay(result)
      arguments = result.fetch("retry")
      return replay_publish(result) if result["node"] == "PUBLISH" && arguments["command"] == "complete"
      options = arguments.except("command").transform_keys(&:to_sym)
      @run.coordinator.public_send(arguments.fetch("command"), result.fetch("node"), result.fetch("attempt_id"), **options)
    end

    # A saved result can outlive the draft. Repeat the read-only checks before
    # the missing events are committed, without pushing or creating another PR.
    def replay_publish(result)
      context = StepContext.new(@run, @services, result.fetch("node"), result.fetch("attempt_id"))
      Steps::Publish.new.call(context, replay: true)
    end
  end
end
