# frozen_string_literal: true

require "open3"
require_relative "check"
require_relative "inside_path"

module Giraffe
  class Doctor
    # Warns when Git's effective core.hooksPath lies outside the repository. Never prints a raw home path.
    class HooksPathAdvisory
      def initialize(data, home:)
        @data, @home = data, home
      end

      def call
        return [] if data["checkout_hooks"] == "refuse" || !external?
        [warning]
      end

      private

      attr_reader :data, :home

      def warning
        Check.warn("hooks_path", summary: "Git core.hooksPath points outside the repository",
                                 detail: "Hooks live in #{redacted}; Seatbelt BUILD shells block reads under ~/",
                                 fix: "Set checkout_hooks: refuse, or point core.hooksPath inside the repository")
      end

      def external?
        return false if hooks_path.nil? || hooks_path == File::NULL
        roots.none? { |root| InsidePath.call(hooks_path, root: root) }
      end

      def roots = [data["git_root"], git("rev-parse", "--path-format=absolute", "--git-common-dir")].compact

      def hooks_path
        value = git("config", "--path", "--get", "core.hooksPath")
        value && File.expand_path(value, data["git_root"])
      end

      def redacted
        return "a directory outside the repository" unless InsidePath.call(hooks_path, root: home)
        hooks_path.start_with?("#{home}/") ? "~/#{hooks_path.delete_prefix("#{home}/")}" : "a directory under ~/"
      end

      def git(*args)
        out, _err, status = Open3.capture3("git", "-C", data["git_root"], *args)
        out.strip if status.success? && !out.strip.empty?
      rescue SystemCallError
        nil
      end
    end
  end
end
