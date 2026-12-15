# frozen_string_literal: true

require_relative "step_context"
require_relative "steps"

module Giraffe
  # Finishes a result that a crash left half recorded, by repeating the coordinator command it saved.
  class Replay
    POST_PUBLICATION = %w[CI-WATCH BOT-FEEDBACK VALIDATE REVIEW-APP DESC-SYNC DONE].freeze

    def initialize(run, services)
      @run, @services = run, services
    end

    def call(result)
      arguments = result.fetch("retry")
      return replay_publish(result) if result["node"] == "PUBLISH" && arguments["command"] == "complete"
      confirm_post_publication(result) if POST_PUBLICATION.include?(result["node"]) && arguments["command"] != "defer_delivery"
      options = arguments.except("command").transform_keys(&:to_sym)
      @run.coordinator.public_send(arguments.fetch("command"), result.fetch("node"), result.fetch("attempt_id"), **options)
    end

    private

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

    def context(result) = StepContext.new(@run, @services, result.fetch("node"), result.fetch("attempt_id"))
  end
end
