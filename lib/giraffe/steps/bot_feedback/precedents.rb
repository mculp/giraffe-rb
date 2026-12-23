# frozen_string_literal: true

module Giraffe
  module Steps
    class BotFeedback
      # What the ledger already says about a feedback item, under its current revision or the one it replaced. GitHub
      # and the bots touch old comments after every push, so a new revision is often a finding that was already judged.
      class Precedents
        CARRIED = %w[finding fixed declined not_actionable].freeze

        def initialize(manifest, previous:)
          @ledger = manifest.fetch("ledger").to_h { |entry| [entry.values_at("feedback_id", "revision"), entry] }
          @earlier = Array(previous && previous["feedback"]).to_h { |item| [item.values_at("feedback_id", "revision"), item] }
        end

        def recorded(item) = ledger.dig(item.values_at("feedback_id", "revision"), "decision")

        # A finding stays a finding through an edit, so that a repair can still be recognized as its fix.
        def prior(item) = recorded(item) || ("finding" if replaced(item)&.fetch("decision") == "finding")

        # The decision on the replaced revision, when that revision reported the same finding.
        def carried(item)
          entry, before = replaced(item), earlier[replaced_key(item)]
          return unless entry && before && CARRIED.include?(entry["decision"])
          entry.slice("decision", "reason", "candidate_sha") if FindingText.same_finding?(before["body"], item["body"])
        end

        private

        attr_reader :ledger, :earlier

        def replaced(item) = ledger[replaced_key(item)]
        def replaced_key(item) = item.values_at("feedback_id", "previous_revision")
      end
    end
  end
end
