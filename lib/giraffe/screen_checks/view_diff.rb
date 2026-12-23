# frozen_string_literal: true

require_relative "../../../scripts/spec_audit_contract"

module Giraffe
  class ScreenChecks
    # Classifies changed paths to decide whether a diff touches view, UI, frontend, template, or stylesheet code.
    class ViewDiff
      VIEW_EXT = /\.(?:erb|haml|slim|html|htm|css|scss|sass|less|styl|jsx|tsx|vue|svelte|heex|leex|ejs|hbs|mustache|liquid|twig|pug|jade|astro|svg)\z/i
      VIEW_DIR = %r{(?:\A|/)(?:views|frontend|ui|panel|components|assets|stylesheets|styles|templates|layouts|pages|screens|public|static|web|client|javascript|javascripts|packs)/}i
      BACKEND_RUBY = %r{\Alib/.+\.rb\z}
      # Ruby named for what it draws, by its file or any directory above it, may be a screen.
      SCREEN_NAME = %r{(?:\A|[/_])(?:views?|components?|helpers?|panels?|pages?|layouts?|templates?|screens?|themes?|styles?|html|css|ui|render(?:er)?)(?:[_/]|\.rb\z)}i
      UNSEEN = %r{\A(?:tests?|spec)/.+\.rb\z|\Adocs/.+\.md\z}

      GLOB = File::FNM_PATHNAME | File::FNM_EXTGLOB | File::FNM_DOTMATCH

      def initialize(patterns: [], mode: "screen_checks")
        @patterns = Array(patterns).map { |item| item.to_s.strip.delete_prefix("./") }.reject(&:empty?)
        @mode = mode
      end

      def any_changed?(git:, worktree:, from:, to:)
        return false if from == to
        any_path?(changed_files(git: git, worktree: worktree, from: from, to: to))
      rescue StandardError
        true
      end

      # Whether every changed file is Ruby under lib/ that draws no screen, a Ruby test or a page of docs. An empty or
      # unreadable diff says nothing, so it is not.
      def backend_only?(git:, worktree:, from:, to:)
        files = changed_files(git: git, worktree: worktree, from: from, to: to)
        files.any? && files.all? { |path| UNSEEN.match?(path) || backend_file?(path) }
      rescue StandardError
        false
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

      def backend_file?(path) = BACKEND_RUBY.match?(path) && !VIEW_DIR.match?(path) && !SCREEN_NAME.match?(path)

      # Both sides of a rename count, and -z leaves a name with unusual characters unquoted.
      def changed_files(git:, worktree:, from:, to:)
        git.call(worktree, "diff", "--no-renames", "--name-only", "-z", "#{from}..#{to}").split("\0")
      end

      def custom_match?(path)
        patterns.any? { |pat| path.start_with?(pat) || File.fnmatch?(recursive(pat), path, GLOB) }
      end

      # fnmatch reads a closing ** as *, which would stop at the first directory below it.
      def recursive(pattern) = pattern.gsub(%r{(?<=\A|/)\*\*(?=\z|[,\}])}, "**/*")
    end
  end
end
