# frozen_string_literal: true

module PrGraph
  module Contracts
    class FeedbackLedger
      LEDGER_KEYS = %w[decision feedback_id processed_at reason revision].freeze
      OPTIONAL_LEDGER_KEYS = %w[candidate_sha].freeze
      JUDGED_DECISIONS = %w[clean finding fixed declined not_actionable].freeze
      SETTLED_FINDING_DECISIONS = %w[fixed declined not_actionable].freeze
      DECISIONS = (JUDGED_DECISIONS + %w[ignored_human no_content resolved outdated deleted blocked_unknown_author]).freeze

      def initialize(entries, checks:)
        @checks = checks
        @entries = index(entries)
      end

      def validate!(identities)
        entries.each_key do |key|
          checks.fail!("feedback ledger references an unknown identity #{key.first}") unless identities.key?(key.first)
        end
        identities.each_value { |item| validate_decision!(item, decision: decision_for(item)) }
      end

      def decision_for(item)
        entries[entry_key(item)]&.fetch("decision")
      end

      def checked_overall(items)
        derived = overall(items)
        validate_clean!(items) if derived == "clean"
        derived
      end

      private

      attr_reader :checks, :entries

      def validate_clean!(items)
        undecided = items.select { |item| FeedbackItem.actionable?(item) && decision_for(item) == "clean" }
        return if undecided.empty?

        checks.fail!("feedback overall clean requires a fixed, declined, or not_actionable decision on " \
                     "#{undecided.map { |item| item['feedback_id'] }.join(', ')}")
      end

      def overall(items)
        decisions = items.map { |item| decision_for(item) }
        return "blocked" if decisions.include?("blocked_unknown_author")
        return "pending" if decisions.any?(&:nil?)
        return "findings" if decisions.include?("finding")

        "clean"
      end

      def index(rows)
        indexed = rows.to_h { |row| index_entry!(row) }
        checks.fail!("duplicate feedback ledger identity and revision") unless indexed.length == rows.length
        indexed
      end

      def index_entry!(row)
        validate_entry!(row)
        [entry_key(row), row]
      end

      def entry_key(row)
        [row.fetch("feedback_id"), row.fetch("revision")]
      end

      def validate_entry!(entry)
        checks.object!(entry, label: "feedback ledger entry")
        fields = entry.slice(*(entry.keys - OPTIONAL_LEDGER_KEYS))
        checks.exact_keys!(fields, fields: LEDGER_KEYS, label: "feedback ledger entry")
        validate_entry_fields!(entry)
        validate_candidate!(entry)
      end

      def validate_entry_fields!(entry)
        checks.identity!(entry["feedback_id"], label: "feedback ledger identity")
        checks.sha256!(entry["revision"], label: "feedback ledger revision")
        checks.fail!("feedback ledger decision is invalid") unless DECISIONS.include?(entry["decision"])
        checks.identity!(entry["reason"], label: "feedback ledger reason")
        checks.timestamp!(entry["processed_at"], label: "feedback ledger processed_at")
      end

      def validate_candidate!(entry)
        if entry["decision"] == "fixed"
          checks.git_sha!(entry["candidate_sha"], label: "fixed feedback candidate_sha")
        elsif entry.key?("candidate_sha")
          checks.fail!("only fixed feedback may carry candidate_sha")
        end
      end

      def validate_decision!(item, decision:)
        required = required_decision(item)
        return validate_required!(item, required: required, decision: decision) if required

        checks.fail!("active automated feedback requires a #{JUDGED_DECISIONS.join(', ')} decision") if decision && !JUDGED_DECISIONS.include?(decision)
      end

      def validate_required!(item, required:, decision:)
        checks.fail!("feedback #{item['feedback_id']} requires ledger decision #{required}") unless decision == required
      end

      def required_decision(item)
        return "deleted" if item["remote_state"] == "deleted"
        return item["resolution_state"] if %w[resolved outdated].include?(item["resolution_state"])

        author_decision(item)
      end

      def author_decision(item)
        classification = item.dig("author", "classification")
        return "blocked_unknown_author" if classification == "unknown"
        return "ignored_human" if classification == "human"

        "no_content" if item["body"].strip.empty?
      end
    end
  end
end
