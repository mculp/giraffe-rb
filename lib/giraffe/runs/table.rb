# frozen_string_literal: true

require "time"

module Giraffe
  class Runs
    # Human-readable rendering of a Runs::Listing.
    class Table
      HEADER = %w[RUN TICKET STATUS STEP COST PR UPDATED].freeze
      TITLE_WIDTH = 40

      def initialize(listing, now: Time.now)
        @listing = listing
        @now = now
      end

      def to_s
        return "No runs found in #{listing.runs_dir}." if listing.rows.empty?
        rows = listing.rows.map { |row| cells(row) }
        header = HEADER + [rows.any? { |row| !row.last.empty? } ? "DETAILS" : ""]
        lines = align([header, *rows])
        (lines + footer).join("\n")
      end

      def self.elapsed(seconds)
        seconds = [seconds.floor, 0].max
        return "#{seconds}s" if seconds < 60
        return "#{seconds / 60}m" if seconds < 3600
        seconds < 86_400 ? "#{seconds / 3600}h" : "#{seconds / 86_400}d"
      end

      private

      attr_reader :listing, :now

      def cells(row)
        status = row.status + (row.restored ? " (restored)" : "")
        [row.run_id[0, 8], title(row.ticket), status, row.step, cost(row), row.pr || "-", age(row.updated_at), details(row)]
      end

      def cost(row)
        return "-" unless row.settled_usd
        settled = dollars(row.settled_usd)
        row.reserved_usd&.positive? ? "#{settled} (+#{dollars(row.reserved_usd)} held)" : settled
      end

      def dollars(value)
        return format("$%.8f", value).sub(/0+\z/, "") if value.positive? && value < 0.01
        format("$%.2f", value)
      end

      def details(row)
        fields = row.hierarchy
        parent = fields[:parent_run_id]
        [project(fields), ("parent:#{parent[0, 8]}" if parent), selector(row.selector)].compact.join("  ")
      end

      def project(fields)
        return unless fields[:kind] == "project"
        name = ["project", fields[:project_mode]].compact.join(":")
        return name unless fields[:child_count]
        [name, "#{fields[:delivered_count]}/#{fields[:child_count]} delivered", errors(fields[:child_launch_error_count])].compact.join(" ")
      end

      def errors(count)
        "(#{count} launch #{count == 1 ? 'error' : 'errors'})" if count.positive?
      end

      def selector(summary)
        return unless summary
        return "sel:#{summary[:test_count]}" unless summary[:fallback]
        code = summary[:reason_code]
        code ? "sel:fallback(#{code})" : "sel:fallback"
      end

      def title(ticket)
        text = "#{ticket['id']}: #{ticket['title']}".gsub(/\s+/, " ")
        text.length > TITLE_WIDTH ? "#{text[0, TITLE_WIDTH - 3]}..." : text
      end

      def age(stamp)
        self.class.elapsed(now - Time.parse(stamp))
      rescue ArgumentError, TypeError
        "-"
      end

      def align(rows)
        widths = rows.transpose.map { |col| col.map(&:length).max }
        rows.map { |row| row.each_with_index.map { |cell, i| cell.ljust(widths[i]) }.join("  ").rstrip }
      end

      def footer
        listing.skipped.positive? ? ["", "Note: #{listing.skipped} unreadable run(s) skipped."] : []
      end
    end
  end
end
