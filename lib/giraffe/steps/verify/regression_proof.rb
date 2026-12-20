# frozen_string_literal: true

require "fileutils"
require_relative "../../config/repo_location"
require_relative "../../safe_path"
require_relative "spec_command"

module Giraffe
  module Steps
    class Verify
      # A reproduced bug owes a spec that fails on the base and passes on the candidate.
      class RegressionProof
        def initialize(context) = @context = context

        def call(candidate)
          path = changed_spec(candidate)
          return unless path
          compare(path, candidate: candidate)
        end

        private

        attr_reader :context

        def git = context.git
        def worktree = context.worktree
        def base_sha = context.base_sha

        def changed_spec(candidate)
          report = context.artifact("repro_report")
          return unless report["status"] == "reproduced"
          report.fetch("rerun").then { |path| path if changed_paths(candidate).include?(path) }
        rescue Error
          nil
        end

        def changed_paths(candidate)
          git.call(worktree, "diff", "--name-only", "--diff-filter=AMR", base_sha, candidate).lines.map(&:strip)
        end

        def compare(path, candidate:)
          source = File.binread(SafePath.new(worktree).file(path))
          fixed = at_commit(candidate, path: path)
          broken = at_commit(base_sha, path: path, source: source)
          {"spec" => path, "base" => proof(base_sha, result: broken), "candidate" => proof(candidate, result: fixed)}
        end

        # Generated files from an earlier run cannot count as a failing regression proof.
        def at_commit(sha, path:, source: nil)
          command = SpecCommand.new(context.run.config["spec_command"], subdir: context.run.config["repo_subdir"]).for(path)
          git.at_commit(worktree, sha: sha) do |tree|
            copy_spec(tree, path: path, source: source) if source
            context.checks.run(Config::RepoLocation.workdir(context.run.config, worktree: tree), commands: [command]).first
          end
        end

        def copy_spec(tree, path:, source:)
          target = SafePath.new(tree).target(path)
          FileUtils.mkdir_p(File.dirname(target))
          File.binwrite(target, source)
        end

        def proof(sha, result:)
          excerpt = result["excerpt"].strip.empty? ? "exit #{result['exit_code']}" : result["excerpt"]
          outcome = !result["exit_code"].zero? ? "fail" : (Checks::TestSummary.skipped?(result) ? "untested" : "pass")
          {"sha" => sha, "result" => outcome, "excerpt" => excerpt}
        end
      end
    end
  end
end
