# frozen_string_literal: true

module Giraffe
  class Init
    # Reports when a .gitignore hides the generated config, following Git's rules. Read-only.
    class GitignoreWarning
      DIRECTORY_PATTERNS = %w[.giraffe .giraffe/].freeze
      MESSAGE = "%s ignores .giraffe/, so git will ignore %s. Narrow .gitignore to .giraffe/runs/ " \
                "so .giraffe/config.yml can be committed."

      # Normalizes one .gitignore line relative to the directory being initialized.
      class Line
        def initialize(prefix:, text:)
          @text = text.strip
          @prefix = prefix
        end

        def negated? = text.start_with?("!")

        def pattern
          return nil if text.empty? || text.start_with?("#")
          rest = text.delete_prefix("!").delete_prefix("**/")
          prefix.empty? ? rest.delete_prefix("/") : scoped(rest)
        end

        private

        attr_reader :text, :prefix

        def scoped(rest)
          return rest.delete_prefix("/").delete_prefix("#{prefix}/") if rest.start_with?("/#{prefix}/")
          rest.start_with?("/") ? nil : rest.delete_prefix("#{prefix}/")
        end
      end

      def initialize(dir:, config_path:, git_root: nil, repo_subdir: nil)
        @dir = File.expand_path(dir)
        @config_path = File.expand_path(config_path)
        @git_root = git_root && File.expand_path(git_root)
        @prefix = repo_subdir.to_s
      end

      def warnings
        return [] unless relative.start_with?(".giraffe/")
        sources.select { |file, prefix| hidden?(scope: prefix, file: file) }.map { |file, _| format(MESSAGE, file, relative) }
      end

      private

      attr_reader :dir, :config_path, :git_root, :prefix

      def relative = @relative ||= config_path.delete_prefix("#{dir}/")

      def sources
        list = [[File.join(dir, ".gitignore"), ""]]
        list << [File.join(git_root, ".gitignore"), prefix] if git_root && git_root != dir && !prefix.empty?
        list.select { |file, _| File.file?(file) }
      end

      def hidden?(scope:, file:)
        lines = File.readlines(file, chomp: true).map { |text| Line.new(prefix: scope, text: text) }
        lines.any? { |line| !line.negated? && DIRECTORY_PATTERNS.include?(line.pattern) } || file_hidden?(lines)
      end

      def file_hidden?(lines)
        lines.reduce(false) do |state, line|
          next state unless [".giraffe/*", relative].include?(line.pattern)
          !line.negated?
        end
      end
    end
  end
end
