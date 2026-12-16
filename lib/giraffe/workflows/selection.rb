# frozen_string_literal: true

module Giraffe
  module Workflows
    # Judges a selector's recorded output before a test node may narrow its run. Anything but a usable selection
    # for this candidate returns a reason code, and the caller then runs the full configured test set.
    module Selection
      CODES = %w[selection_empty selection_invalid selection_unavailable selection_stale].freeze
      MAX_TESTS = 500

      # Returns [entries, nil] for a usable selection, or [nil, reason_code].
      # `current` holds the "candidate_sha" and "subject" the selection must have been made for.
      def self.judge(source, name:, current:, worktree:)
        value = source.fetch("outputs", {})[name] if source.is_a?(Hash)
        code = source_problem(source, current: current) || value_problem(value)
        return [nil, code] if code
        rows = entries(value, worktree: worktree)
        rows ? [rows, nil] : [nil, "selection_invalid"]
      end

      def self.source_problem(source, current:)
        return "selection_unavailable" unless source.is_a?(Hash) && source["status"] == "completed"
        return "selection_stale" if source["candidate_sha"] != current["candidate_sha"] || source["subject"] != current["subject"]
        source["reason_code"] if CODES.include?(source["reason_code"])
      end

      def self.value_problem(value)
        return "selection_invalid" unless value.is_a?(Array)
        "selection_empty" if value.empty?
      end

      def self.entries(value, worktree:)
        return nil if value.size > MAX_TESTS
        rows = value.map { |row| entry(row, worktree: worktree) }
        rows.all? && rows.map { |row| row["path"] }.uniq.size == rows.size ? rows : nil
      end

      def self.entry(row, worktree:)
        return unless row.is_a?(Hash) && row.keys.sort == %w[path reason] && row.values.all?(String)
        return unless existing?(row["path"], worktree: worktree) && !row["reason"].strip.empty? && row["reason"].size <= 300
        {"path" => row["path"], "reason" => row["reason"]}
      end

      # A test the candidate does not contain, or a path leading out of it, is never run.
      def self.existing?(path, worktree:)
        return false if path.empty? || path.include?("\0") || path.start_with?("-", "/") || path.split("/").include?("..")
        full = File.join(worktree, path)
        File.file?(full) && !File.symlink?(full) && inside?(full, worktree: worktree)
      end

      def self.inside?(full, worktree:)
        File.realpath(full).start_with?("#{File.realpath(worktree)}/")
      rescue SystemCallError
        false
      end
    end
  end
end
