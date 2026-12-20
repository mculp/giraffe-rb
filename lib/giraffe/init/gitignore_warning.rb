# frozen_string_literal: true

require "open3"
require "pathname"

module Giraffe
  class Init
    # Read-only check: warns when a repository .gitignore hides the generated config.
    class GitignoreWarning
      def initialize(dir:, config_path:, git_root:)
        @dir = dir
        @config_path = config_path
        @git_root = git_root
      end

      def warnings
        rel = relative_config
        return [] unless rel

        entry = ignore_entry(rel)
        entry ? [message(entry)] : []
      end

      private

      attr_reader :dir, :config_path, :git_root

      def relative_config
        return nil if git_root.to_s.empty?

        root = real(git_root)
        file = File.join(real(File.dirname(config_path)), File.basename(config_path))
        return nil unless file.start_with?("#{root}/") && settings_dir?(file)

        file.delete_prefix("#{root}/")
      end

      def settings_dir?(file)
        base = real(dir)
        file.start_with?("#{base}/") && file.delete_prefix("#{base}/").split("/")[0...-1].include?(".giraffe")
      end

      def real(path)
        full = File.expand_path(path)
        return File.realpath(full) if File.exist?(full)

        File.join(real(File.dirname(full)), File.basename(full))
      end

      def ignore_entry(rel)
        out = check_ignore(rel)
        fields = out.to_s.split("\0")
        repository_rule?(fields) ? [fields[0], fields[2]] : nil
      end

      def check_ignore(rel)
        out, _err, status = Open3.capture3("git", "-C", git_root, "check-ignore", "-z", "-v", "--stdin", stdin_data: "#{rel}\0")
        status.success? ? out : nil
      rescue SystemCallError
        nil
      end

      def repository_rule?(fields)
        source, _line, pattern = fields
        return false if source.nil? || pattern.nil? || pattern.start_with?("!")

        File.basename(source) == ".gitignore" && !Pathname.new(source).absolute?
      end

      def message(entry)
        source, pattern = entry.map { |text| text.gsub(/[[:cntrl:]]/, "?") }
        "#{source} ignores .giraffe/config.yml (matching pattern: #{pattern}), so git will not track it. " \
          "Narrow the rule to .giraffe/runs/ so .giraffe/config.yml can be committed."
      end
    end
  end
end
