# frozen_string_literal: true

module PrGraph
  module GitHub
    class FeedbackLedger
      def self.overall(items, ledger:)
        decisions = ledger.to_h { |entry| [key(entry), entry.fetch("decision")] }
        values = items.map { |item| decisions[key(item)] }
        return "blocked" if values.include?("blocked_unknown_author")
        return "pending" if values.any?(&:nil?)
        values.include?("finding") ? "findings" : "clean"
      end

      def self.key(entry) = [entry.fetch("feedback_id"), entry.fetch("revision")]

      def initialize(previous, decisions:, observed:)
        @prior = Array(previous && previous["ledger"]).to_h { |entry| [self.class.key(entry), entry] }
        @requested = FeedbackDecisions.parse(decisions)
        @observed = observed
      end

      def compile(items)
        unknown = requested.keys - items.map { |item| self.class.key(item) }
        FeedbackValues.fail!("decision references unknown feedback revision #{unknown.first.join('@')}") if unknown.any?
        entries = prior.values.dup
        items.each { |item| update(entries, item: item) }
        entries.sort_by { |entry| self.class.key(entry) }
      end

      private

      attr_reader :prior, :requested, :observed

      Selection = Data.define(:item, :choice, :prior) do
        def settles?
          prior && prior["decision"] == "finding" && FeedbackContract::SETTLED_FINDING_DECISIONS.include?(choice.fetch("decision"))
        end
      end

      def update(entries, item:)
        selection = select(item)
        return unless selection
        check_transition!(selection)
        entries.delete(selection.prior) if selection.settles?
        entries << entry(selection)
      end

      def select(item)
        key = self.class.key(item)
        choice = decide(item, explicit: requested[key])
        return if !choice || (prior.key?(key) && !requested[key])
        Selection.new(item, choice, prior[key])
      end

      def decide(item, explicit:)
        automatic = FeedbackDecisions.automatic(item)
        verify_explicit!(item, explicit: explicit, automatic: automatic) if explicit
        explicit || automatic
      end

      def verify_explicit!(item, explicit:, automatic:)
        if automatic && explicit.fetch("decision") != automatic.fetch("decision")
          FeedbackValues.fail!("feedback #{item['feedback_id']} requires automatic decision #{automatic.fetch('decision')}")
        end
        return unless explicit.fetch("decision") == "clean" && FeedbackContract.actionable?(item)
        FeedbackValues.fail!("feedback #{item['feedback_id']} is an automated finding; decide fixed, declined, or not_actionable")
      end

      def check_transition!(selection)
        previous = selection.prior
        return unless previous && previous["decision"] != selection.choice.fetch("decision") && !selection.settles?
        FeedbackValues.fail!("feedback #{selection.item['feedback_id']} revision was already processed as #{previous['decision']}")
      end

      def entry(selection)
        previous = selection.prior
        time = selection.settles? || !previous ? observed : previous.fetch("processed_at", nil) || observed
        selection.item.slice("feedback_id", "revision").merge(selection.choice.slice("decision", "reason"))
          .merge("processed_at" => time).merge(selection.choice.slice("candidate_sha"))
      end
    end

    module FeedbackDecisions
      REMOTE = {
        "deleted" => "feedback was deleted remotely",
        "resolved" => "review thread was resolved remotely",
        "outdated" => "review thread is outdated remotely"
      }.freeze

      AUTHOR = {
        "unknown" => ["blocked_unknown_author", "author identity is missing, or neither a Bot nor allowlisted"],
        "human" => ["ignored_human", "human-authored feedback is outside the automated gate"]
      }.freeze

      def self.parse(decisions)
        return {} unless decisions
        FeedbackValues.fail!("feedback decisions must be a JSON object") unless decisions.is_a?(Hash)
        rows = decisions["decisions"]
        FeedbackValues.fail!("feedback decisions require exactly a decisions array") unless decisions.keys == ["decisions"] && rows.is_a?(Array)
        rows.each_with_object({}) { |row, result| collect(row, into: result) }
      end

      def self.automatic(item)
        remote = remote_decision(item)
        return {"decision" => remote, "reason" => REMOTE.fetch(remote)} if remote
        author = AUTHOR[item.dig("author", "classification")]
        return {"decision" => author.first, "reason" => author.last} if author
        {"decision" => "no_content", "reason" => "automated feedback has no textual content"} if item["body"].strip.empty?
      end

      def self.remote_decision(item)
        return "deleted" if item["remote_state"] == "deleted"
        resolution = item["resolution_state"]
        resolution if %w[resolved outdated].include?(resolution)
      end

      def self.collect(row, into:)
        validate!(row)
        key = FeedbackLedger.key(row)
        FeedbackValues.fail!("duplicate feedback decision #{key.join('@')}") if into.key?(key)
        into[key] = row
      end

      def self.validate!(row)
        FeedbackValues.fail!("feedback decision must be a JSON object") unless row.is_a?(Hash)
        validate_fields!(row)
        FeedbackValues.identity!(row["feedback_id"], label: "feedback decision identity")
        FeedbackValues.pattern!(row["revision"], label: "feedback decision revision", pattern: FeedbackContract::SHA256)
        validate_choice!(row)
      end

      def self.validate_fields!(row)
        expected = row["decision"] == "fixed" ? %w[candidate_sha decision feedback_id reason revision] : %w[decision feedback_id reason revision]
        FeedbackValues.fail!("feedback decision fields are invalid") unless row.keys.sort == expected
      end

      def self.validate_choice!(row)
        allowed = FeedbackContract::JUDGED_DECISIONS
        FeedbackValues.fail!("feedback decision must be one of #{allowed.join(', ')}") unless allowed.include?(row["decision"])
        FeedbackValues.pattern!(row["candidate_sha"], label: "fixed feedback candidate SHA", pattern: EventLog::GIT_SHA) if row["decision"] == "fixed"
        FeedbackValues.identity!(row["reason"], label: "feedback decision reason")
      end

      private_class_method :collect, :validate!, :validate_fields!, :validate_choice!, :remote_decision
    end
  end
end
