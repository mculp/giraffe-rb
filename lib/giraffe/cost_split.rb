# frozen_string_literal: true

require_relative "call_ledger"

module Giraffe
  # Partitions recorded call charges into settled spend, held reservations, and conservative total.
  module CostSplit
    def self.of(run)
      ledger = CallLedger.new(run)
      totals(ledger.entries.values.select { |entry| entry.key?("charge") }, total: ledger.spent)
    end

    def self.totals(entries, total:)
      reserved, settled = entries.partition { |entry| entry["state"] == "started" }
      {"total_usd" => total, "settled_usd" => sum(settled), "reserved_usd" => sum(reserved)}
    end

    def self.sum(entries) = entries.sum(0.0) { |entry| entry.fetch("charge") }.round(8)
  end
end
