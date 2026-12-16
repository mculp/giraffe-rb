# frozen_string_literal: true

require_relative "temper_kind"

module PrGraph
  module Contracts
    class InvalidCandidate
      def initialize(index:) = (@index = index)
      def refusal = "candidate must be a JSON object"
      def refusal_record(reason) = {"index" => index, "title" => nil, "reason" => reason}

      private

      attr_reader :index
    end

    class TemperCandidate
      def initialize(candidate, index:, rule:)
        @candidate, @index, @rule = candidate, index, rule
      end

      def refusal = rule.unknown_refusal || source_refusal || content_refusal

      def refusal_record(reason) = {"index" => index, "title" => candidate["title"], "reason" => reason}

      def origin_uri(pr)
        "#{pr}#pr-graph:#{source.fetch('record')}:#{source.fetch('key')}"
      end

      def operation(pr, existing:)
        verdict = existing ? {"verdict" => "duplicate-skip", "matched_on" => "origin_uri", "existing_ref" => existing} : {"verdict" => "new"}
        rule.decorate(operation_fields(pr).merge(verdict))
      end

      private

      attr_reader :candidate, :index, :rule

      def source = candidate["source"]

      def operation_fields(pr)
        {"local_id" => "c#{index + 1}", "verdict" => nil, "doc_type" => rule.doc_type,
         "title" => candidate.fetch("title"), "origin_uri" => origin_uri(pr), "body" => body(pr),
         "textual_or_interpreted" => candidate.fetch("textual_or_interpreted"), "source_span" => candidate.fetch("source_span")}
      end

      def source_refusal
        return 'source must be {"record", "key"}' unless source.is_a?(Hash) && !source["key"].to_s.strip.empty?

        rule.refusal_for(source["record"])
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
