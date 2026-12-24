# frozen_string_literal: true

require_relative "step_context"
require_relative "steps"

module Giraffe
  # Finishes a result that a crash left half recorded, by repeating the coordinator command it saved.
  class Replay
    POST_PUBLICATION = %w[CI-WATCH BOT-FEEDBACK VALIDATE REVIEW-APP DESC-SYNC DONE].freeze

    def initialize(run:, services:)
      @run, @services = run, services
    end

    def call(result)
      arguments = result.fetch("retry")
      return if run.coordinator.finish_added_node(result)
      return replay_publish(result) if result["node"] == "PUBLISH" && arguments["command"] == "complete"
      confirm_post_publication(result) if POST_PUBLICATION.include?(result["node"]) && arguments["command"] != "defer_delivery"
      dispatch(result, arguments: arguments)
    end

    private

    attr_reader :run, :services

    def dispatch(result, arguments:)
      node, attempt_id = result.fetch("node"), result.fetch("attempt_id")
      return run.coordinator.defer_delivery(node, attempt_id: attempt_id, gate: arguments.fetch("gate")) if arguments.fetch("command") == "defer_delivery"
      return run.coordinator.complete(node, attempt_id: attempt_id, completion: build_completion(arguments)) if arguments.fetch("command") == "complete"
      return run.coordinator.fail(node, attempt_id: attempt_id, failure: build_failure(arguments)) if arguments.fetch("command") == "fail"
      raise Error, "unknown coordinator replay command #{arguments.fetch('command').inspect}"
    end

    def build_completion(arguments)
      publication = arguments.key?("pr") ? PrGraph::Coordinator::Publication.new(pr: arguments.fetch("pr"), candidate_sha: arguments.fetch("candidate_sha")) : nil
      PrGraph::Coordinator::Completion.new(findings: arguments.fetch("findings", 0), publication: publication, disposition: arguments["disposition"])
    end

    def build_failure(arguments)
      PrGraph::Coordinator::Failure.new(reason: arguments.fetch("reason"), failure_id: arguments.fetch("failure_id"),
                                        revision: arguments.fetch("revision"), findings: arguments.fetch("findings", 1))
    end

    # An interrupted post-publication attempt is finished from the result and effect records it saved: the coordinator
    # command is repeated as saved, which appends the missing events and rewrites neither the closed attempts nor the
    # history, and the step makes no effect again. Before that, the pull request is read back, and the saved result is
    # not completed if the live pull request is no longer the one and the head it was recorded for.
    def confirm_post_publication(result)
      Steps.for(result.fetch("node")).confirm(context(result))
    end

    # A saved result can outlive the draft. Repeat the read-only checks before
    # the missing events are committed, without pushing or creating another PR.
    def replay_publish(result)
      Steps::Publish.new.call(context(result), replay: true)
    end

    def context(result) = StepContext.new(run: run, services: services, node: result.fetch("node"), attempt: result.fetch("attempt_id"))
  end
end
