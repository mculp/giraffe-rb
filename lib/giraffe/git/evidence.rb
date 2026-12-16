# frozen_string_literal: true

require_relative "../command"

module Giraffe
  class Git
    # Pushes files (UI screenshots) to a dedicated evidence branch without touching
    # the working tree or the pull request head.
    class Evidence
      def initialize(git, repo, branch:)
        @git, @repo, @branch = git, repo, branch
        @command = Command.new
      end

      def publish(files:, message:)
        entries = files.to_h { |name, path| ["screenshots/#{name}", blob(path)] }
        tree = write_tree(entries)
        commit = commit_tree(tree, message)
        @git.call(@repo, "-c", "core.hooksPath=/dev/null", "push", "--force", "origin", "#{commit}:refs/heads/#{@branch}")
        commit
      end

      private

      def blob(path)
        @git.call(@repo, "hash-object", "-w", "--no-filters", File.expand_path(path))
      end

      def commit_tree(tree, message)
        @git.call(@repo, "-c", "commit.gpgsign=false", "commit-tree", tree, "-m", message).strip
      end

      def write_tree(entries)
        rows = tree_rows(entries)
        @command.run!(["git", "mktree"], cwd: @repo, input: "#{rows.sort.join("\n")}\n").strip
      end

      def tree_rows(entries)
        leaf, nested = entries.partition { |path, _| !path.include?("/") }
        leaf.map { |path, sha| "100644 blob #{sha}\t#{path}" } + nested_rows(nested)
      end

      def nested_rows(nested)
        nested.group_by { |path, _| path.split("/", 2).first }.sort.map do |name, rows|
          children = rows.to_h { |path, sha| [path.split("/", 2).last, sha] }
          "040000 tree #{write_tree(children)}\t#{name}"
        end
      end
    end
  end
end
