# frozen_string_literal: true

require_relative "../command"

module Giraffe
  module Eval
    # Classifies changed and untracked files in a candidate repository against base_sha for scope hygiene.
    class ScopeInspector
      ALLOWED_PREFIXES = %w[lib/ scripts/ bin/ tests/ evals/ data/ config/].freeze
      ALLOWED_DOCS = %r{\A(?:docs|prompts|references)/.+\.md\z}
      LOCKFILES = %w[Gemfile.lock package-lock.json yarn.lock pnpm-lock.yaml].freeze
      FORBIDDEN_FILES = %w[.sandi-judgments.json .sandi-baseline.json].freeze
      FORBIDDEN_PREFIXES = %w[.github/ .claude/ .codex/].freeze
      # Command puts this in place of bytes that are not UTF-8, so the name no longer finds its file and no check can judge it.
      UNREADABLE = "\uFFFD"
      TEMP_NAME = /\A(?:probe|debug|repro|scratch|tmp)[_-]?\w*\.rb\z|\A(?:probe|scratch|tmp)(?:[_-]\w*)?\.md\z|\.(?:tmp|orig|rej|log|patch)\z|\A\.DS_Store\z/

      def initialize(directory, base_sha:, command: Command.new)
        @directory, @base_sha, @command = directory, base_sha, command
      end

      def inspect_changes
        files = changed_files
        unexpected = files.select { |path| unexpected?(path) }
        {changed_files: files, changed_rb_files: files.select { |p| p.end_with?(".rb") && File.file?(full(p)) },
         new_test_files: added_test_files, changed_files_count: files.size,
         unexpected_files: unexpected, scope_clean: unexpected.empty?}
      end

      private

      attr_reader :directory, :base_sha, :command

      def changed_files
        return [] unless File.directory?(directory)
        (diff_names + untracked_names).uniq.sort
      end

      def diff_names
        names(["diff", "--no-renames", "--name-only", "-z", base_sha])
      end

      def untracked_names
        names(["ls-files", "--others", "--exclude-standard", "-z"])
      end

      def added_test_files
        (diff_added + untracked_names).uniq.select { |p| p.match?(%r{\Atests/.+_test\.rb\z}) && File.file?(full(p)) }.sort
      end

      def diff_added
        names(["diff", "--name-only", "--diff-filter=A", "-z", base_sha])
      end

      def unexpected?(path)
        return true if FORBIDDEN_FILES.include?(path) || LOCKFILES.include?(path) || path.include?(UNREADABLE)
        return true if FORBIDDEN_PREFIXES.any? { |prefix| path.start_with?(prefix) }
        return true if File.basename(path).start_with?(".env") || TEMP_NAME.match?(File.basename(path))
        !ALLOWED_DOCS.match?(path) && ALLOWED_PREFIXES.none? { |prefix| path.start_with?(prefix) }
      end

      def full(path) = File.join(directory, path)

      # -z leaves a name with unusual characters unquoted.
      def names(args) = git(args).split("\0").reject(&:empty?)

      def git(args)
        result = command.capture(["git", *args], cwd: directory)
        result["status"].zero? ? result["stdout"] : ""
      end
    end
  end
end
