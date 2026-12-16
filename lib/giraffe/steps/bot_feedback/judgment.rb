# frozen_string_literal: true

module Giraffe
  module Steps
    class BotFeedback
      # Uses GitHub's automatic decisions as a filter. The read-only model sees only the finding and code evidence.
      class Judgment
        def initialize(context) = @context = context

        def self.open_findings(manifest)
          decisions = manifest.fetch("ledger").to_h { |entry| [entry.values_at("feedback_id", "revision"), entry["decision"]] }
          manifest.fetch("feedback").filter_map do |item|
            item.slice("feedback_id", "revision", "body", "thread_id") if decisions[item.values_at("feedback_id", "revision")] == "finding"
          end
        end

        def decide(manifest, previous)
          return [] if manifest["overall"] == "blocked"
          @manifest, @previous = manifest, previous
          ledger = manifest.fetch("ledger").to_h { |entry| [identity(entry).values, entry["decision"]] }
          manifest.fetch("feedback").filter_map { |item| decision(item, ledger[identity(item).values]) }
        end

        private

        def identity(item) = item.slice("feedback_id", "revision")

        def decision(item, prior)
          return unless prior.nil? || (prior == "finding" && newer_candidate?)
          output = assess(item, prior)
          materialize(item, output) unless output["decision"] == prior
        end

        def materialize(item, output)
          entry = identity(item).merge(output.slice("decision", "reason"))
          output["decision"] == "fixed" ? entry.merge("candidate_sha" => @manifest.fetch("candidate_sha")) : entry
        end

        def newer_candidate? = @previous && @previous["candidate_sha"] != @manifest["candidate_sha"]

        def assess(item, prior)
          unit = Digest::SHA256.hexdigest(JSON.generate([identity(item), prior, @previous&.dig("candidate_sha")]))
          @context.ask("bot_feedback", inputs: evidence(item, prior), unit: unit) { |output| validate(output, prior) }
        end

        def validate(output, prior)
          return output unless output["decision"] == "fixed"
          return output if prior == "finding" && newer_candidate? && !repair_diff.empty?
          raise InvalidOutput, "A fixed finding requires a previously recorded finding and a newer diff."
        end

        def evidence(item, prior)
          thread = @manifest.fetch("threads").find { |row| row["thread_id"] == item["thread_id"] }
          {"feedback" => item.slice("kind", "body", "relevant_sha"), "location" => thread&.slice("path", "line"),
           "prior_decision" => prior, "previous_candidate" => @previous&.dig("candidate_sha"),
           "candidate" => @manifest.fetch("candidate_sha"), "repair_diff" => (repair_diff if prior == "finding")}
        end

        def repair_diff
          @repair_diff ||= @context.git.diff(@context.worktree, base: @previous.fetch("candidate_sha"))
        end
      end
    end
  end
end
