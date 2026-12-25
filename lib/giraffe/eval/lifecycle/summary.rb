# frozen_string_literal: true

module Giraffe
  module Eval
    module Lifecycle
      # One arm's results in numbers. A trial that the bench broke says nothing about the arm, so it counts only in the cost.
      class Summary
        OUTCOMES = %w[ready unsure false_ready stopped].freeze

        def initialize(rows)
          @rows, @graded = rows, rows.select { |row| OUTCOMES.include?(row["outcome"]) }
        end

        def to_h
          counts = OUTCOMES.to_h { |outcome| [outcome, graded.count { |row| row["outcome"] == outcome }] }
          {"trials" => graded.size, **counts, "drafts" => graded.count { |row| row["draft"] }, "cost_usd" => cost(rows),
           "cost_per_ready_usd" => per_ready(counts["ready"]), "median_minutes" => median(graded.map { |row| row["minutes"] })}
        end

        private

        attr_reader :rows, :graded

        def cost(rows) = rows.sum(0.0) { |row| row["cost_usd"] }.round(2)
        def per_ready(count) = count.zero? ? nil : (cost(graded) / count).round(2)
        def median(values) = values.empty? ? nil : values.sort.then { |sorted| ((sorted[(sorted.size - 1) / 2] + sorted[sorted.size / 2]) / 2.0).round(1) }
      end
    end
  end
end
