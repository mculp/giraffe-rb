# frozen_string_literal: true

require "fileutils"
require "json"
require "time"
require_relative "comparison"
require_relative "markdown"

module Giraffe
  module Eval
    # The bench's result, written as scorecard.json for programs and scorecard.md for people.
    class Scorecard
      def initialize(header) = @header = header

      def dry(checks)
        base.merge("mode" => "dry_run", "checks" => checks, "verified" => checks.all? { |row| row["verified"] })
      end

      def live(rows)
        summary = %w[a b].to_h { |side| [side, SideSummary.new(rows.select { |row| row.side == side }).to_h] }
        base.merge("mode" => "live", "summary" => summary, "comparison" => Comparison.new(rows).to_h, "rows" => rows.map { |row| record(row) })
      end

      def self.write(data, out_dir:)
        FileUtils.mkdir_p(out_dir)
        File.write(File.join(out_dir, "scorecard.json"), "#{JSON.pretty_generate(data)}\n")
        File.write(File.join(out_dir, "scorecard.md"), Markdown.new(data).render)
      end

      private

      attr_reader :header

      def base = {"schema_version" => 1, "generated_at" => Time.now.utc.iso8601}.merge(header)
      def record(row) = row.to_h.transform_keys(&:to_s).merge("cost_usd" => row.cost_usd, "verified_and_passed" => row.verified_and_passed)
    end
  end
end
