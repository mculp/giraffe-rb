# frozen_string_literal: true

module PrGraph
  module GitHub
    # Matches and filters non-blocking CI checks configured in ignored_checks by exact name, glob, or /regex/.
    module IgnoredChecks
      module_function

      def filter_rows(rows, patterns:)
        list = normalize(patterns)
        return rows if list.empty?
        rows.reject { |row| ignored?(row, patterns: list) }
      end

      def filter_manifest(manifest, patterns:)
        list = normalize(patterns)
        return manifest if list.empty?
        kept = manifest.fetch("checks", []).reject { |row| ignored?(row, patterns: list) }
        recompute(manifest, checks: kept)
      end

      def ignored?(row, patterns:)
        candidates(row["logical_id"].to_s).any? { |name| patterns.any? { |pattern| match?(name, pattern: pattern) } }
      end

      def normalize(patterns) = Array(patterns).map { |item| item.to_s.strip }.reject(&:empty?)

      def candidates(logical_id)
        short = short_name(logical_id)
        short && short != logical_id ? [logical_id, short] : [logical_id]
      end

      def short_name(logical_id)
        return logical_id.delete_prefix("status:") if logical_id.start_with?("status:")
        logical_id.split(":", 3).last if logical_id.start_with?("check:")
      end

      def match?(name, pattern:)
        return regex_match?(name, pattern: pattern) if regex_pattern?(pattern)
        name == pattern || File.fnmatch?(pattern, name, File::FNM_EXTGLOB)
      end

      def regex_pattern?(pattern) = pattern.length >= 2 && pattern.start_with?("/") && pattern.end_with?("/")

      def regex_match?(name, pattern:)
        Regexp.new(pattern[1..-2]).match?(name)
      rescue RegexpError
        name == pattern
      end

      def recompute(manifest, checks:)
        authoritative = checks.group_by { |row| row["logical_id"] }.values.map { |rows| rows.max_by { |row| row["attempt"].to_i } }
        ids = authoritative.map { |row| row.fetch("run_id") }.sort
        manifest.merge("checks" => checks, "authoritative_run_ids" => ids, "overall" => overall(authoritative))
      end

      def overall(authoritative)
        return "pending" if authoritative.empty? || authoritative.any? { |row| row["state"] == "pending" }
        return "failed" if authoritative.any? { |row| %w[failed cancelled].include?(row["state"]) }
        "passed"
      end
    end

    # Wraps any CI adapter so both CI-WATCH and DONE's LiveCi observe the exact same ignored_checks filtering.
    class FilteredCiAdapter
      def self.wrap(adapter, patterns:)
        list = IgnoredChecks.normalize(patterns)
        list.empty? ? adapter : new(adapter, patterns: list)
      end

      def initialize(adapter, patterns:)
        @adapter, @patterns = adapter, patterns
      end

      def reconcile_ci(**args)
        IgnoredChecks.filter_manifest(adapter.reconcile_ci(**args), patterns: patterns)
      end

      def respond_to_missing?(name, *) = adapter.respond_to?(name)
      def method_missing(name, *, **, &) = adapter.public_send(name, *, **, &)

      private

      attr_reader :adapter, :patterns
    end
  end
end
