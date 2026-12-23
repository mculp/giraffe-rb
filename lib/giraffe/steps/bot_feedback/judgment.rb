# frozen_string_literal: true

module Giraffe
  module Steps
    class BotFeedback
      # Decides what GitHub's automatic decisions leave open. A finding its bot withdrew, or one already judged under an
      # earlier revision, is settled from the record. The read-only model sees only the rest, with the code evidence.
      class Judgment
        WITHDRAWN = {"decision" => "not_actionable", "reason" => "the reviewer that reported this marked it resolved in its thread"}.freeze

        def initialize(context, manifest:, previous:)
          @context, @manifest, @previous = context, manifest, previous
          @precedents = Precedents.new(manifest, previous: previous)
          @threads = ReviewThreads.new(manifest)
        end

        def decide
          return [] if manifest["overall"] == "blocked"
          manifest.fetch("feedback").filter_map { |item| decision(item) }
        end

        private

        attr_reader :context, :manifest, :previous, :precedents, :threads

        def decision(item)
          recorded = precedents.recorded(item)
          return unless [nil, "finding"].include?(recorded)
          choice = known(item) || judged(item)
          item.slice("feedback_id", "revision").merge(choice) unless choice["decision"] == recorded
        end

        # An earlier finding is judged again once there is a newer candidate that may have fixed it.
        def known(item)
          return WITHDRAWN if threads.withdrawn?(item)
          return if precedents.prior(item) == "finding" && newer_candidate?
          precedents.recorded(item) ? {"decision" => "finding"} : precedents.carried(item)
        end

        def judged(item)
          output = assess(item).slice("decision", "reason")
          output["decision"] == "fixed" ? output.merge("candidate_sha" => manifest.fetch("candidate_sha")) : output
        end

        def newer_candidate? = previous && previous["candidate_sha"] != manifest["candidate_sha"]

        def assess(item)
          prior = precedents.prior(item)
          unit = Digest::SHA256.hexdigest(JSON.generate([item.slice("feedback_id", "revision"), prior, previous&.dig("candidate_sha")]))
          context.ask("bot_feedback", inputs: evidence(item, prior: prior), unit: unit) { |output| validate(output, prior: prior) }
        end

        def validate(output, prior:)
          return output unless output["decision"] == "fixed"
          return output if repaired?(prior) && !repair_diff.empty?
          raise InvalidOutput, "A fixed finding requires a previously recorded finding and a newer diff."
        end

        def evidence(item, prior:)
          feedback = item.slice("kind", "relevant_sha").merge("body" => FindingText.redacted(item["body"]), "severity" => FindingText.severity(item["body"]))
          {"feedback" => feedback, "location" => threads.location(item),
           "prior_decision" => prior, "previous_candidate" => previous&.dig("candidate_sha"),
           "candidate" => manifest.fetch("candidate_sha"), "repair_diff" => (repair_diff if repaired?(prior))}
        end

        def repaired?(prior) = prior == "finding" && newer_candidate?

        def repair_diff
          @repair_diff ||= context.git.diff(context.worktree, base: previous.fetch("candidate_sha"))
        end
      end
    end
  end
end
