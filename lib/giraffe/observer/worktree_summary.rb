# frozen_string_literal: true

require "open3"
require_relative "../../../scripts/event_log"
require_relative "artifact_preview"

module Giraffe
  class Observer
    # Read-only candidate branch, commit count, and changed-file diff summary for runs with a local worktree.
    class WorktreeSummary
      MAX_FILES = 24

      def self.of(run)
        new(run).call
      end

      def initialize(run)
        @run = run
        @worktree = File.join(run.directory, "worktree")
      end

      def call
        return unless valid_worktree?
        head = git("rev-parse", "HEAD")
        build(head, base: base_sha) if valid_sha?(head)
      rescue StandardError
        nil
      end

      private

      attr_reader :run, :worktree

      def valid_worktree?
        File.directory?(worktree) && !File.symlink?(worktree) && git("rev-parse", "--is-inside-work-tree") == "true"
      end

      def build(head, base:)
        branch = git("rev-parse", "--abbrev-ref", "HEAD")
        commits = valid_sha?(base) ? git("rev-list", "--count", "#{base}..#{head}").to_i : 0
        diff = diff_stats(base: base, head: head, commits: commits)
        {"branch" => branch, "head_sha" => head, "base_sha" => (base if valid_sha?(base)),
         "commit_count" => commits, "dirty" => dirty?, **diff}.compact
      end

      def diff_stats(base:, head:, commits:)
        raw = valid_sha?(base) && commits.positive? ? git("diff", "--numstat", "#{base}..#{head}") : git("diff", "--numstat", "HEAD")
        rows = raw.to_s.lines.filter_map { |line| parse_numstat(line) }
        ins, del = rows.sum { |row| row["insertions"] }, rows.sum { |row| row["deletions"] }
        {"files" => rows.first(MAX_FILES), "files_total" => rows.size, "insertions" => ins, "deletions" => del, "summary" => summary_text(rows.size, insertions: ins, deletions: del)}
      end

      def parse_numstat(line)
        ins, del, path = line.chomp.split("\t", 3)
        return unless path && !path.empty? && !ArtifactPreview::ABSOLUTE_PATH.match?(path)
        {"path" => path, "insertions" => ins.to_i, "deletions" => del.to_i}
      end

      def summary_text(count, insertions:, deletions:)
        return "No file changes" if count.zero?
        "#{count} #{count == 1 ? 'file' : 'files'} changed, +#{insertions} -#{deletions}"
      end

      def dirty?
        !git("status", "--porcelain").to_s.empty?
      end

      def base_sha
        artifacts = run.coordinator.recorded_view(verify_blobs: false).dig("state", "artifacts") || []
        record = artifacts.reverse.find { |row| %w[worktree_manifest repro_report].include?(row["family"]) && row["status"] == "current" }
        record ? read_base_sha(record) : nil
      end

      def read_base_sha(record)
        path = File.join(run.directory, record.fetch("content_ref"))
        return unless File.file?(path) && !File.symlink?(path)
        JSON.parse(File.read(path, encoding: Encoding::UTF_8))["base_sha"]
      end

      def valid_sha?(value) = value.is_a?(String) && PrGraph::EventLog::GIT_SHA.match?(value)

      def git(*args)
        out, _err, status = Open3.capture3("git", "--no-optional-locks", "-C", worktree, *args)
        status.success? ? out.force_encoding(Encoding::UTF_8).strip : nil
      end
    end
    private_constant :WorktreeSummary
  end
end
