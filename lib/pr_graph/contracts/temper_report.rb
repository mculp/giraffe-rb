# frozen_string_literal: true

module PrGraph
  module Contracts
    class TemperReport
      def initialize(text: TemperText.new)
        @text = text
      end

      def render(plan, refused:)
        return "Temper: nothing to propose." if plan["resources"].empty? && refused.empty?

        lines = ["Temper candidates for #{plan['roadmap_context']}:", "", "| Verdict | Type | Source | Title |", "| --- | --- | --- | --- |"]
        plan["resources"].each { |op| lines << operation_line(op) }
        refused.each { |item| lines << "" << refusal_line(item) }
        lines.join("\n")
      end

      private

      attr_reader :text

      def operation_line(op)
        title = text.line(op['title']).gsub('|', '\\|')
        "| #{op['verdict']} | #{op['doc_type']} | #{op['textual_or_interpreted']} | #{title} |"
      end

      def refusal_line(item)
        title = item["title"]
        title = "candidate #{item['index'] + 1}" unless title
        "Refused: #{title} (#{item['reason']})"
      end
    end
  end
end
