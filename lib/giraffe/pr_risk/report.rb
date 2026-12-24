# frozen_string_literal: true

require_relative "../../pr_graph/content/content_scan"

module Giraffe
  class PrRisk < Steps::PostPublication
    # The assessment as the run keeps it and as the pull request shows it. The level is the highest of the areas, decided
    # here so that the label can never disagree with the reasons under it.
    class Report
      LEVELS = %w[low medium high].freeze
      AREAS = {"reach" => "Reach", "reversibility" => "Reversibility", "data" => "Data", "security" => "Security", "proof" => "Proof"}.freeze

      def initialize(output)
        @output = output
      end

      def level = LEVELS[areas.values.map { |area| LEVELS.index(area.fetch("level")) }.max]
      def record = output.slice("verdict", "areas", "verify_first").merge("level" => level)

      def text(candidate)
        ["### Risk: #{level}", plain(output.fetch("verdict")), area_lines.join("\n"), "**Verify first**", first_lines.join("\n"),
         "_Assessed by Giraffe at `#{candidate[0, 7]}`. Advice for the reviewer; it does not block the pull request._"].join("\n\n")
      end

      private

      attr_reader :output

      def areas = output.fetch("areas")

      def area_lines
        AREAS.map { |key, label| "- **#{label}:** #{areas.dig(key, 'level')}. #{plain(areas.dig(key, 'reason'))}" }
      end

      def first_lines
        output.fetch("verify_first").each_with_index.map { |item, index| "#{index + 1}. `#{plain(item['ref']).delete('`')}`: #{plain(item['reason'])}" }
      end

      # The model read the ticket and the diff, so its words must not notify anyone, hide markup or carry a secret.
      def plain(text)
        PrGraph::ContentScan.redact(text).gsub(/\s+/, " ").strip.gsub("<", "&lt;").gsub(/@(?=\w)/, "@\u200B")
      end
    end
    private_constant :Report
  end
end
