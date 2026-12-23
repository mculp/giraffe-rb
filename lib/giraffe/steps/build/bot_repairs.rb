# frozen_string_literal: true

module Giraffe
  module Steps
    class Build
      # The bot findings BUILD was last sent back to repair. They outlive the repair itself, through later VERIFY and
      # CI-WATCH rounds, until BOT-FEEDBACK judges the pull request again, so no round undoes them unknowingly.
      module BotRepairs
        KEY = "bot_feedback_repairs"

        def self.record(context, findings:)
          context.checkpoint(KEY, value: findings) unless context.run.state.dig("runtime", KEY).to_a == findings
        end

        def self.for_review(runtime)
          findings = runtime[KEY].to_a
          findings.empty? ? {} : {KEY => findings}
        end

        # The batch that makes the repair already has the findings as its assignment.
        def self.for_writer(runtime, assignment:)
          assignment.dig("post_publication_feedback", "node") == "BOT-FEEDBACK" ? {} : for_review(runtime)
        end
      end
    end
  end
end
