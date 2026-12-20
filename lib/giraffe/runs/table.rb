# frozen_string_literal: true

require "time"

module Giraffe
  class Runs
    # Human-readable rendering of a Runs::Listing.
    class Table
      HEADER = %w[RUN TICKET STATUS STEP PR UPDATED].freeze
      TITLE_WIDTH = 40

      def initialize(listing, now: Time.now)
        @listing = listing
        @now = now
      end

      def to_s
        return "No runs found in #{listing.runs_dir}." if listing.rows.empty?
        lines = align([HEADER, *listing.rows.map { |row| cells(row) }])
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
        [row.run_id[0, 8], title(row.ticket), row.status + (row.restored ? " (restored)" : ""), row.step, row.pr || "-", age(row.updated_at)]
      end

      def title(ticket)
        text = "#{ticket['id']}: #{ticket['title']}".gsub(/\s+/, " ")
        text.length > TITLE_WIDTH ? "#{text[0, TITLE_WIDTH - 3]}..." : text
      end

      def age(stamp) = self.class.elapsed(now - Time.parse(stamp))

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
