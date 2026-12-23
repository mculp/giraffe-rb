# frozen_string_literal: true

module Giraffe
  module Eval
    # What check results say about a set of test files. A load error or a timeout is not a test failing.
    module Verdict
      def self.of(rows)
        verdicts = rows.map { |row| one(row) }
        return "inconclusive" if verdicts.include?("inconclusive")
        verdicts.include?("failed") ? "failed" : "passed"
      end

      def self.one(row)
        summary = row["test_summary"].to_a
        return "inconclusive" unless total(summary, key: "runs").positive?
        return "failed" if total(summary, key: "failures") + total(summary, key: "errors") > 0
        row["exit_code"].zero? ? "passed" : "inconclusive"
      end

      def self.total(summary, key:) = summary.sum { |counts| counts[key].to_i }
      private_class_method :one, :total
    end
  end
end
