# frozen_string_literal: true

module PrGraph
  module Contracts
    class FeedbackItem
      FEEDBACK_KEYS = %w[author body content_sha256 feedback_id kind previous_revision relevant_sha remote_id remote_state resolution_state revision review_state thread_id updated_at].freeze
      AUTHOR_KEYS = %w[classification id login type].freeze
      KINDS = %w[issue_comment review review_comment].freeze
      AUTHOR_CLASSIFICATIONS = %w[automated human unknown].freeze
      REMOTE_STATES = %w[active deleted].freeze
      RESOLUTION_STATES = %w[unresolved resolved outdated not_applicable].freeze

      def initialize(checks:)
        @checks = checks
      end

      def validate!(item, threads:)
        validate_identity!(item)
        validate_author!(item["author"])
        validate_state!(item)
        validate_thread!(item, threads: threads)
        validate_review!(item)
      end

      def self.actionable?(item)
        item.dig("author", "classification") == "automated" && item["remote_state"] == "active" &&
          %w[review review_comment].include?(item["kind"]) && !item["body"].strip.empty?
      end

      private

      attr_reader :checks

      def validate_identity!(item)
        checks.exact_keys!(item, fields: FEEDBACK_KEYS, label: "feedback item")
        checks.identity!(item["feedback_id"], label: "feedback identity")
        checks.identity!(item["remote_id"], label: "feedback remote identity")
        checks.fail!("feedback kind is invalid") unless KINDS.include?(item["kind"])
        validate_content!(item)
      end

      def validate_content!(item)
        checks.sha256!(item["revision"], label: "feedback revision")
        checks.sha256!(item["content_sha256"], label: "feedback content_sha256")
        checks.fail!("feedback body must be a string") unless item["body"].is_a?(String)
      end

      def validate_author!(author)
        checks.exact_keys!(author, fields: AUTHOR_KEYS, label: "feedback author")
        classification = author["classification"]
        checks.fail!("feedback author classification is invalid") unless AUTHOR_CLASSIFICATIONS.include?(classification)
        return validate_unknown_author!(author) if classification == "unknown"

        %w[id login type].each { |field| checks.identity!(author[field], label: "feedback author #{field}") }
      end

      def validate_unknown_author!(author)
        %w[id login type].each do |field|
          value = author[field]
          checks.fail!("unknown feedback author #{field} must be a string or null") unless value.nil? || value.is_a?(String)
        end
      end

      def validate_state!(item)
        checks.git_sha!(item["relevant_sha"], label: "feedback relevant_sha") if item["relevant_sha"]
        checks.fail!("feedback remote state is invalid") unless REMOTE_STATES.include?(item["remote_state"])
        checks.fail!("feedback resolution state is invalid") unless RESOLUTION_STATES.include?(item["resolution_state"])
        checks.timestamp!(item["updated_at"], label: "feedback updated_at")
        checks.sha256!(item["previous_revision"], label: "feedback previous_revision") if item["previous_revision"]
      end

      def validate_thread!(item, threads:)
        return validate_thread_identity!(item["thread_id"], threads: threads) if item["kind"] == "review_comment"

        checks.fail!("only review comments may carry a thread identity") if item["thread_id"]
      end

      def validate_thread_identity!(id, threads:)
        checks.identity!(id, label: "review comment thread identity")
        checks.fail!("review comment references an unknown thread") unless threads.key?(id)
      end

      def validate_review!(item)
        if item["kind"] == "review"
          checks.identity!(item["review_state"], label: "review state")
        elsif item["review_state"]
          checks.fail!("only reviews may carry review_state")
        end
      end
    end
  end
end
