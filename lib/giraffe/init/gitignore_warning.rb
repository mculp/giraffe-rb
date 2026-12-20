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
        attr_reader :file

        def initialize(prefix:, text:, file: nil)
          @text = text.strip
          @prefix = prefix
          @file = file
        end

        def negated? = text.start_with?("!")

        def pattern
          return nil if text.empty? || text.start_with?("#")
          body = text.delete_prefix("!")
          prefix.empty? ? body.delete_prefix("**/").delete_prefix("/") : scoped(body)
        end

        private

        attr_reader :text, :prefix

        # Git anchors a pattern with a leading or interior slash to the .gitignore's own directory.
        def scoped(body)
          return recursive(body.delete_prefix("**/")) if body.start_with?("**/")
          return body unless body.start_with?("/") || body.chomp("/").include?("/")
          rooted = body.delete_prefix("/")
          rooted.start_with?("#{prefix}/") ? rooted.delete_prefix("#{prefix}/") : nil
        end

        # A leading **/ may spell out a directory path that ends the target's root-relative path.
        def recursive(rest)
          parts = prefix.split("/")
          suffix = parts.each_index.map { |i| parts.drop(i).join("/") }.find { |s| rest.start_with?("#{s}/") }
          suffix ? rest.delete_prefix("#{suffix}/") : rest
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
        culprit = hiding_file
        culprit ? [format(MESSAGE, culprit, relative)] : []
      end

      private

      attr_reader :dir, :config_path, :git_root, :prefix

      def relative = @relative ||= config_path.delete_prefix("#{dir}/")

      # Files apply root first, so a nearer .gitignore overrides it unless a directory is excluded.
      def sources
        list = []
        list << [File.join(git_root, ".gitignore"), prefix] if git_root && git_root != dir && !prefix.empty?
        list << [File.join(dir, ".gitignore"), ""]
        list.select { |file, _| File.file?(file) }
      end

      def lines
        sources.flat_map do |file, scope|
          File.readlines(file, chomp: true).map { |text| Line.new(prefix: scope, text: text, file: file) }
        end
      end

      def hiding_file
        all = lines
        directory = excluding_directory(all)
        directory ? directory.file : file_hider(all)
      end

      # Directory rules apply in order, so a later directory negation re-includes the directory.
      def excluding_directory(all)
        all.select { |line| DIRECTORY_PATTERNS.include?(line.pattern) }
           .reduce(nil) { |hider, line| line.negated? ? nil : line }
      end

      def file_hider(all)
        all.reduce(nil) do |hider, line|
          next hider unless [".giraffe/*", relative].include?(line.pattern)
          line.negated? ? nil : line.file
        end
      end
    end
  end
end
