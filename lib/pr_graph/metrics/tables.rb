# frozen_string_literal: true

module PrGraph
  module Metrics
    module Formatting
      def self.duration(seconds)
        seconds = seconds.to_i
        return "#{seconds}s" if seconds < 60
        return format("%dm%02ds", seconds / 60, seconds % 60) if seconds < 3600
        format("%dh%02dm", seconds / 3600, (seconds % 3600) / 60)
      end

      def self.tokens(number)
        number >= 1_000_000 ? format("%.1fM", number / 1_000_000.0) : format("%.1fk", number / 1000.0)
      end
    end

    class TimelineTable
      HEADER = format("%-14s %6s %8s %9s %9s %9s  %s", "NODE", "ITERS", "ATTEMPTS", "ACTIVE", "WAIT", "ELAPSED", "STATE").freeze

      def initialize(rows) = @rows = rows

      def print
        return if rows.empty?
        totals
        puts HEADER
        puts "-" * HEADER.length
        rows.sort_by { |row| [Timeline.node_order(row[:node]), row[:node]] }.each { |row| print_row(row) }
      end

      private

      attr_reader :rows

      def totals
        active, wait, elapsed = %i[active wait elapsed].map { |field| Formatting.duration(rows.sum { |row| row[field] }) }
        puts "Attempt time: #{active} active + #{wait} wait = #{elapsed} elapsed"
        puts "Attempt totals sum parallel work and may exceed run wall. Wait is the union of armed wake intervals within each attempt."
        puts
      end

      def print_row(row)
        state = row[:open].positive? ? "#{row[:open]} open" : "closed"
        durations = row.values_at(:active, :wait, :elapsed).map { |seconds| Formatting.duration(seconds) }
        puts format("%-14s %6d %8d %9s %9s %9s  %s", *row.values_at(:node, :iterations, :attempts), *durations, state)
      end
    end

    class UsageTable
      HEADER = format("%-14s %6s %9s %9s %9s %9s %9s  %s", "NODE", "AGENTS", "COST", "FRESH-IN", "CACHE-W", "CACHE-R", "OUT", "MODELS").freeze

      def initialize(usage) = @usage = usage

      def print
        rows = usage.by_node
        print_usage(rows) unless rows.empty?
        print_uncounted(usage.without_tokens)
      end

      private

      attr_reader :usage

      def print_usage(rows)
        puts "\n## Token usage (from usage events)", HEADER, "=" * HEADER.length
        rows.sort_by { |row| Timeline.node_order(row[:node]) }.each { |row| print_row(row) }
        totals(rows)
        unpriced = rows.flat_map { |row| row[:unpriced] }.uniq
        puts "warning: no pricing for model(s) #{unpriced.join(', ')}, cost understated" if unpriced.any?
      end

      def print_row(row)
        puts format("%-14s %6d %9s %9s %9s %9s %9s  %s", row[:node], row[:agents], format("$%.2f", row[:cost]),
                    *formatted_tokens(row[:tokens]), row[:models].keys.join(","))
      end

      def formatted_tokens(tokens)
        [tokens[:input], tokens[:cache_w5] + tokens[:cache_w1], tokens[:cache_read], tokens[:output]].map { |number| Formatting.tokens(number) }
      end

      def totals(rows)
        counts = Usage::TOKEN_FIELDS.to_h { |field| [field, rows.sum { |row| row[:tokens][field] }] }
        puts "=" * HEADER.length
        puts format("%-14s %6s %9s %9s %9s %9s %9s", "TOTAL", "", format("$%.2f", rows.sum { |row| row[:cost] }), *formatted_tokens(counts))
      end

      def print_uncounted(rows)
        return if rows.empty?
        puts "\n## Models without token counts"
        rows.each { |row| print_uncounted_row(row) }
      end

      def print_uncounted_row(row)
        label = " [#{row['label']}]" if row["label"]
        note = " (#{row['note']})" if row["note"]
        puts "  #{row['node']}: #{row['model']}#{label}#{note}"
      end
    end
  end
end
