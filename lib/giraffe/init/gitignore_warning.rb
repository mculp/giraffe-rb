# frozen_string_literal: true

require "open3"

module Giraffe
  class Init
    # Warns, read-only, when Git ignores the generated .giraffe/ config file.
    class GitignoreWarning
      def self.for(dir:, config_path:, git_root:)
        new(dir: dir, config_path: config_path, git_root: git_root).warnings
      end

      def initialize(dir:, config_path:, git_root:)
        @dir = real(dir)
        @config_path = real(File.expand_path(config_path))
        @git_root = git_root && real(git_root)
      end

      def warnings
        return [] unless git_root && checkable?
        match = ignore_match
        match ? [message(match[0], pattern: match[1])] : []
      rescue SystemCallError
        []
      end

      private

      attr_reader :dir, :config_path, :git_root

      def real(path)
        File.realpath(path)
      rescue SystemCallError
        parent = File.dirname(path)
        return File.expand_path(path) if parent == path
        File.join(real(parent), File.basename(path))
      end

      def checkable?
        inside?(config_path, root: git_root) && inside?(config_path, root: dir) && relative_to(dir).split("/").include?(".giraffe")
      end

      def inside?(path, root:)
        path.start_with?(root.end_with?("/") ? root : "#{root}/")
      end

      def relative_to(root)
        config_path.delete_prefix("#{root}/")
      end

      def ignore_match
        out, _err, status = Open3.capture3("git", "-C", git_root, "check-ignore", "-z", "-v", "--no-index",
          "--stdin", stdin_data: "#{relative_to(git_root)}\0")
        return unless status.success?
        source, _line, pattern, = out.split("\0")
        [source, pattern] if repo_ignore_file?(source) && !pattern.to_s.empty? && !pattern.start_with?("!")
      end

      def repo_ignore_file?(source)
        return false if source.to_s.empty? || File.basename(source) != ".gitignore"
        return true unless source.start_with?("/")
        inside?(real(source), root: git_root)
      end

      def message(source, pattern:)
        "Git ignores .giraffe/config.yml (pattern '#{pattern}' in #{source}), so it cannot be committed. " \
          "Narrow #{source} to '.giraffe/runs/' so .giraffe/config.yml can be committed."
      end
    end
  end
end
