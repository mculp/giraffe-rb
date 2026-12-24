# frozen_string_literal: true

require_relative "../doctor"

module Giraffe
  class Init
    # Formats human-readable output for `bin/giraffe init` preview and write modes.
    class Formatter
      def self.format(result) = new(result).format

      def initialize(result) = @result = result

      def format
        sections = [summary_block, yaml_block, doctor_block, warnings_block, footer_note].compact
        sections.join("\n\n")
      end

      private

      attr_reader :result

      def detected = result.fetch("detected")

      def summary_block
        lines = [header_line, "Repository: #{result['dir']}", "Config:     #{result['config_path']}"]
        lines << "Stack:      #{detected['stack']}"
        lines << "Base:       #{detected['base']} (PR base: #{detected['pr_base']})"
        lines.concat(detail_lines)
        lines.join("\n")
      end

      def detail_lines
        [subdir_line, github_line, "Runner:     #{detected['runner']} (#{detected['runner_note']})", checks_line, docs_line].compact
      end

      def subdir_line = detected["repo_subdir"] && "Subdir:     #{detected['repo_subdir']} (git root: #{detected['git_root']})"
      def github_line = detected["github_repo"] && "GitHub:     #{detected['github_repo']}"
      def checks_line = Array(detected["checks"]).any? ? "Checks:     #{detected['checks'].map { |c| c.join(' ') }.join(', ')}" : nil
      def docs_line = Array(detected["instructions"]).any? ? "Docs:       #{detected['instructions'].join(', ')}" : nil

      def header_line
        result["written"] ? "Giraffe initialized." : "Giraffe init preview (read-only; pass --write to save):"
      end

      def yaml_block
        "--- #{result['config_path']} ---\n#{result['yaml'].chomp}"
      end

      def doctor_block
        report = result.fetch("doctor") { result["doctor_preview"] }
        report ? Doctor.format(report) : nil
      end

      def warnings_block
        items = Array(result["warnings"])
        items.any? ? (["Warnings:"] + items.map { |item| "  - #{item}" }).join("\n") : nil
      end

      def footer_note
        target = detected["suggested_runs_dir"]
        return "Note: runs are stored outside the plugin checkout at #{target} (keep runs_dir out-of-tree for Orca plugins)." if target
        "Note: runs are stored under .giraffe/runs/ (add .giraffe/runs/ to .gitignore if you track .giraffe/config.yml)."
      end
    end
  end
end
