# frozen_string_literal: true

module Giraffe
  module Auspecs
    # What a selector tool prints. `tests` holds the path and reason rows a linked test node reads. It is empty on a
    # fallback, which makes that node run the full configured test set.
    Result = Data.define(:tests, :fallback, :reason) do
      def self.selected(tests, total:)
        new(tests: tests, fallback: false, reason: "selected #{tests.size} test path(s) from #{total} audited check(s)")
      end

      def self.full(reason) = new(tests: [], fallback: true, reason: reason)

      def fallback? = fallback
      def paths = tests.map { |row| row.fetch("path") }
    end
  end
end
