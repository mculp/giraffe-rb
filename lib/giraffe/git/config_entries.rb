# frozen_string_literal: true

require "digest"
require "open3"

module Giraffe
  class Git
    # A digest of a shared git config's entries in git's own order, since the last of a repeated setting wins, leaving out only the tracking settings of other branches, which sibling
    # worktrees edit freely. Included files are not read, only the include directives themselves.
    class ConfigEntries
      def initialize(branch:)
        @branch = branch
      end

      def digest(path) = Digest::SHA256.hexdigest(entries(path).reject { |entry| other_branch?(entry) }.inspect)

      private

      attr_reader :branch

      def entries(path)
        out, _err, status = Open3.capture3("git", "config", "--file", path, "--list", "--null", chdir: File.dirname(path))
        status.success? ? out.split("\0") : []
      rescue Errno::ENOENT
        []
      end

      # Entries read "key\nvalue", or just "key" for a bare boolean. The subsection is whatever lies between the first
      # and the last dot of a branch key.
      def other_branch?(entry)
        key = entry.split("\n", 2).first.to_s
        head, _, rest = key.partition(".")
        head.casecmp?("branch") && rest.include?(".") && rest.rpartition(".").first != branch
      end
    end
  end
end
