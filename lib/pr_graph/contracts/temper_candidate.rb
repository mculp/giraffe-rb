# frozen_string_literal: true

module PrGraph
  module Contracts
    class TemperCandidate
      # Each kind's doc type, and the run records it may come from. Status, PR links, CI results, cost,
      # and timings have no source record here, so they can never become a candidate.
      KINDS = {
        "approach" => ["decision", %w[implementation_plan]],
        "scope_cut" => ["decision", %w[implementation_plan test_plan]],
        "declined_finding" => ["decision", %w[bot_feedback self_review]],
        "answer" => ["decision", %w[program_answer implementation_plan]],
        "assumption" => ["question", %w[triage_brief implementation_plan test_plan]]
      }.freeze

      def initialize(candidate, index:)
        @candidate = candidate
        @index = index
      end

      def refusal
        return "candidate must be a JSON object" unless candidate.is_a?(Hash)
        return "kind must be one of #{KINDS.keys.join(', ')}" unless KINDS.key?(kind)

        source_refusal || content_refusal
      end

      def refusal_record(reason)
        {"index" => index, "title" => candidate.is_a?(Hash) ? candidate["title"] : nil, "reason" => reason}
      end

      def origin_uri(pr)
        "#{pr}#pr-graph:#{source.fetch('record')}:#{source.fetch('key')}"
      end

      def operation(pr, existing:)
        op = operation_fields(pr)
        op["verdict"] = existing ? "duplicate-skip" : "new"
        op.merge!("matched_on" => "origin_uri", "existing_ref" => existing) if existing
        op["facets"] = {"status" => "open"} if doc_type == "question"
        op
      end

      private

      attr_reader :candidate, :index

      def kind = candidate["kind"]
      def source = candidate["source"]
      def doc_type = KINDS.fetch(kind).first

      def operation_fields(pr)
        {"local_id" => "c#{index + 1}", "verdict" => nil, "doc_type" => doc_type,
         "title" => candidate.fetch("title"), "origin_uri" => origin_uri(pr), "body" => body(pr),
         "textual_or_interpreted" => candidate.fetch("textual_or_interpreted"), "source_span" => candidate.fetch("source_span")}
      end

      def source_refusal
        return 'source must be {"record", "key"}' unless source.is_a?(Hash) && !source["key"].to_s.strip.empty?

        records = KINDS.fetch(kind).last
        "a #{kind} candidate comes from #{records.join(' or ')}, not #{source['record'].inspect}" unless records.include?(source["record"])
      end

      def content_refusal
        return "textual_or_interpreted must be textual or interpreted" unless %w[textual interpreted].include?(candidate["textual_or_interpreted"])

        field = %w[title body source_span].find { |name| candidate[name].to_s.strip.empty? }
        "#{field} must be non-empty text" if field
      end

      def body(pr)
        "#{candidate.fetch('body').strip}\n\n## Source\n\n- #{pr}\n- Run record: #{source['record']} \`#{source['key']}\`\n"
      end
    end
  end
end
