# frozen_string_literal: true

require_relative "../command"
require_relative "fallback"

module Giraffe
  module Auspecs
    # The candidate's checkout: its root, and the commits a plan has to name.
    class Checkout
      TIMEOUT = 15

      def initialize(directory, command:)
        @directory, @command = directory, command
      end

      def root = @root ||= rev_parse("--show-toplevel", problem: "the root is not a git worktree")

      # Auspecs plans against the files on disk, so a candidate that is not checked out has no trustworthy plan.
      def candidate(ref)
        commit(ref).tap do |sha|
          raise Fallback.build("candidate_stale", detail: "the candidate is not checked out") unless sha == commit("HEAD")
        end
      end

      def commit(ref)
        rev_parse("--verify", "--end-of-options", "#{ref}^{commit}", problem: "#{ref} is not a commit here")
      end

      # What a commit holds at a path below the root, or nil when it holds nothing there.
      def content(path, commit:)
        result = git("show", "#{commit}:#{path}")
        result["stdout"].b if result["status"].zero?
      end

      private

      attr_reader :directory, :command

      def git(*args)
        command.capture(["git", *args], cwd: directory, env: ENV.slice(*Command::PROJECT_ENV), clean_env: true, timeout: TIMEOUT)
      end

      def rev_parse(*args, problem:)
        result = git("rev-parse", *args)
        raise Fallback.build("refs_unresolved", detail: problem) unless result["status"].zero?
        result["stdout"].chomp
      end
    end
  end
end
