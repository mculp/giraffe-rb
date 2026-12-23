# frozen_string_literal: true

module Giraffe
  module Steps
    class BotFeedback
      # The open findings as BUILD receives them: where each one is, how severe its bot called it, and its redacted text.
      class RepairHandoff
        IDENTITY = %w[feedback_id revision kind thread_id].freeze

        def self.for(manifest) = new(manifest).findings

        def initialize(manifest)
          @manifest = manifest
          @threads = ReviewThreads.new(manifest)
        end

        def findings
          reasons = manifest.fetch("ledger").select { |entry| entry["decision"] == "finding" }.to_h { |entry| [key(entry), entry["reason"]] }
          manifest.fetch("feedback").filter_map { |item| finding(item, reason: reasons[key(item)]) if reasons.key?(key(item)) }
        end

        private

        attr_reader :manifest, :threads

        def key(row) = row.values_at("feedback_id", "revision")

        def finding(item, reason:)
          item.slice(*IDENTITY).merge(threads.location(item).to_h).merge(
            "comment_id" => item["remote_id"], "reviewed_commit" => item["relevant_sha"], "severity" => FindingText.severity(item["body"]),
            "assessment" => PrGraph::ContentScan.redact(reason.to_s), "body" => FindingText.redacted(item["body"])
          ).compact
        end
      end
    end
  end
end
