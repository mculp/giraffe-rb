# frozen_string_literal: true

require "fileutils"
require_relative "../../checks/test_summary"
require_relative "../../config/repo_location"
require_relative "../../ordered_pool"
require_relative "../../proof_concurrency"
require_relative "../../safe_path"
require_relative "spec_command"

module Giraffe
  module Steps
    class Verify
      # A reproduced bug owes a spec that fails on the base and passes on the candidate. The two sides have
      # checkouts of their own, so they run at once unless `concurrency` is 1. If both raise, the candidate's error wins.
      class RegressionProof
        COMPLETE = %w[exit_code excerpt test_summary].freeze

        # `candidate_baselines` are check results by command, each from a clean checkout of the candidate `call` is given.
        # One for the very command this proof would run there stands in for running it.
        def initialize(context, candidate_baselines: {}, concurrency: ProofConcurrency::MAX)
          @context, @candidate_baselines, @concurrency = context, candidate_baselines, concurrency
        end

        def call(candidate)
          path = changed_spec(candidate)
          return unless path
          compare(path, candidate: candidate)
        end

        private

        attr_reader :context, :candidate_baselines, :concurrency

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
          source, base = File.binread(SafePath.new(worktree).file(path)), base_sha
          sides = [-> { baseline(path) || at_commit(candidate, path: path) }, -> { at_commit(base, path: path, source: source) }]
          fixed, broken = OrderedPool.map(sides, limit: concurrency, &:call)
          {"spec" => path, "base" => proof(base, result: broken), "candidate" => proof(candidate, result: fixed)}
        end

        def baseline(path)
          result = candidate_baselines[command_for(path)]
          result if result && COMPLETE.all? { |key| result.key?(key) }
        end

        def command_for(path) = SpecCommand.new(context.run.config["spec_command"], subdir: context.run.config["repo_subdir"]).for(path)

        # Generated files from an earlier run cannot count as a failing regression proof.
        def at_commit(sha, path:, source: nil)
          git.at_commit(worktree, sha: sha) do |tree|
            copy_spec(tree, path: path, source: source) if source
            context.checks.run(Config::RepoLocation.workdir(context.run.config, worktree: tree), commands: [command_for(path)]).first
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
