# frozen_string_literal: true

module Giraffe
  module Steps
    class BotFeedback
      # Uses GitHub's automatic decisions as a filter. The read-only model sees only the finding and code evidence.
      class Judgment
        Finding = Data.define(:item, :prior) do
          def identity = item.slice("feedback_id", "revision")
        end
        private_constant :Finding

        def initialize(context, manifest:, previous:)
          @context = context
          @manifest = manifest
          @previous = previous
        end

        def self.open_findings(manifest)
          decisions = manifest.fetch("ledger").to_h { |entry| [entry.values_at("feedback_id", "revision"), entry["decision"]] }
          manifest.fetch("feedback").filter_map do |item|
            item.slice("feedback_id", "revision", "body", "thread_id") if decisions[item.values_at("feedback_id", "revision")] == "finding"
          end
        end

        def decide
          return [] if manifest["overall"] == "blocked"
          ledger = manifest.fetch("ledger").to_h { |entry| [entry.values_at("feedback_id", "revision"), entry["decision"]] }
          manifest.fetch("feedback").filter_map { |item| decision(Finding.new(item: item, prior: ledger[item.values_at("feedback_id", "revision")])) }
        end

        private

        attr_reader :context, :manifest, :previous

        def decision(finding)
          prior = finding.prior
          return unless prior.nil? || (prior == "finding" && newer_candidate?)
          output = assess(finding)
          materialize(finding, output: output) unless output["decision"] == prior
        end

        def materialize(finding, output:)
          entry = finding.identity.merge(output.slice("decision", "reason"))
          output["decision"] == "fixed" ? entry.merge("candidate_sha" => manifest.fetch("candidate_sha")) : entry
        end

        def newer_candidate? = previous && previous["candidate_sha"] != manifest["candidate_sha"]

        def assess(finding)
          unit = Digest::SHA256.hexdigest(JSON.generate([finding.identity, finding.prior, previous&.dig("candidate_sha")]))
          context.ask("bot_feedback", inputs: evidence(finding), unit: unit) { |output| validate(output, prior: finding.prior) }
        end

        def validate(output, prior:)
          return output unless output["decision"] == "fixed"
          return output if prior == "finding" && newer_candidate? && !repair_diff.empty?
          raise InvalidOutput, "A fixed finding requires a previously recorded finding and a newer diff."
        end

        def evidence(finding)
          item = finding.item
          thread = manifest.fetch("threads").find { |row| row["thread_id"] == item["thread_id"] }
          {"feedback" => item.slice("kind", "body", "relevant_sha"), "location" => thread&.slice("path", "line"),
           "prior_decision" => finding.prior, "previous_candidate" => previous&.dig("candidate_sha"),
           "candidate" => manifest.fetch("candidate_sha"), "repair_diff" => (repair_diff if finding.prior == "finding")}
        end

        def repair_diff
          @repair_diff ||= context.git.diff(context.worktree, base: previous.fetch("candidate_sha"))
        end
      end
    end
  end
end
