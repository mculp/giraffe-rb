# frozen_string_literal: true

require_relative "../command"

module Giraffe
  module Eval
    # The repository the pinned commits come from. It is only read: no worktree, branch or ref is added to it.
    class Source
      FETCH_ANY = "--upload-pack=git -c uploadpack.allowAnySHA1InWant=true upload-pack"
      IDENTITY = {"user.name" => "Giraffe Eval", "user.email" => "eval@giraffe.invalid", "commit.gpgsign" => "false"}.freeze

      attr_reader :root

      def initialize(root, command: Command.new)
        @root, @command = File.expand_path(root), command
      end

      def commit?(sha) = command.capture(["git", "cat-file", "-e", "#{sha}^{commit}"], cwd: root)["status"].zero?
      def ancestor?(sha, of:) = command.capture(["git", "merge-base", "--is-ancestor", sha, of], cwd: root)["status"].zero?
      def file(path, sha:) = git(root, "show", "#{sha}:#{path}")

      def file?(path, sha:) = command.capture(["git", "cat-file", "-e", "#{sha}:#{path}"], cwd: root)["status"].zero?

      # A repository of its own in +directory+, holding +sha+ and its history and nothing newer, so a model
      # working there cannot read the solution from git, and whatever branches a run makes go with it.
      def checkout(sha, directory:)
        git(root, "init", "-q", "-b", "main", directory)
        IDENTITY.each { |key, value| git(directory, "config", key, value) }
        pin(sha, directory: directory)
      end

      private

      attr_reader :command

      def pin(sha, directory:)
        git(directory, "fetch", "-q", "--no-tags", FETCH_ANY, root, sha)
        git(directory, "reset", "-q", "--hard", sha)
        directory
      end

      def git(cwd, *args) = command.run!(["git", *args], cwd: cwd)
    end
  end
end
