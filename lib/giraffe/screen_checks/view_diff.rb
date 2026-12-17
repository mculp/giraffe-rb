# frozen_string_literal: true

require_relative "../../../scripts/spec_audit_contract"

module Giraffe
  class ScreenChecks
    # Classifies changed paths to decide whether a diff touches view, UI, frontend, template, or stylesheet code.
    class ViewDiff
      VIEW_EXT = /\.(?:erb|haml|slim|html|htm|css|scss|sass|less|styl|jsx|tsx|vue|svelte|heex|leex|ejs|hbs|mustache|liquid|twig|pug|jade|astro|svg)\z/i
      VIEW_DIR = %r{(?:\A|/)(?:views|frontend|ui|panel|components|assets|stylesheets|styles|templates|layouts|pages|screens|public|static|web|client|javascript|javascripts|packs)/}i

      def initialize(patterns: [], mode: "screen_checks")
        @patterns = Array(patterns).map { |item| item.to_s.strip }.reject(&:empty?)
        @mode = mode
      end

      def any_changed?(git:, worktree:, from:, to:)
        return false if from == to
        any_path?(changed_files(git: git, worktree: worktree, from: from, to: to))
      rescue StandardError
        true
      end

      def any_path?(paths)
        files = Array(paths).map { |item| item.to_s.strip }.reject(&:empty?)
        mode == "human_look" && patterns.empty? ? files.any? { |path| !PrGraph::SpecAuditContract.spec_path?(path) } : files.any? { |path| view_file?(path) }
      end

      def view_file?(path)
        return custom_match?(path) if patterns.any?
        return false if PrGraph::SpecAuditContract.spec_path?(path)
        path.match?(VIEW_EXT) || path.match?(VIEW_DIR)
      end

      private

      attr_reader :patterns, :mode

      def changed_files(git:, worktree:, from:, to:)
        git.call(worktree, "diff", "--name-only", "#{from}..#{to}").lines.map(&:strip).reject(&:empty?)
      end

      def custom_match?(path)
        patterns.any? { |pat| path.start_with?(pat) || File.fnmatch?(pat, path, File::FNM_PATHNAME | File::FNM_EXTGLOB) }
      end
    end
  end
end
