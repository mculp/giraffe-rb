# frozen_string_literal: true

require_relative "checks/test_summary"
require_relative "command"
require_relative "config/repo_location"
require_relative "errors"
require_relative "once"
require_relative "../../scripts/spec_audit_contract"

module Giraffe
  # Each proof starts from a fresh checkout. A spec catches a mutation only if the same command passed without it.
  # Proofs may run on several threads at once: they share only what is worked out once for all of them.
  class MutationRunner
    Target = Data.define(:worktree, :candidate)

    def initialize(git:, checks:, target:, **options)
      @git, @checks, @target = git, checks, target
      @production = options.fetch(:production) { default_production(target) }
      @subdir = options.fetch(:subdir, nil)
      @tracked = Once.new { git.tracked_paths(target.worktree) }
      @baselines, @passed, @lock = {}, {}, Mutex.new
    end

    def default_production(target)
      ->(path) { PrGraph::SpecAuditContract.production_source?(path, root: target.worktree) }
    end
    private :default_production

    def prove(patch, command:)
      refuse_new_files!(patch)
      proof_result(baseline(command), mutation: run_mutation(patch, command: command))
    end

    # A new file ignored by Git would not appear in the applied tree's status.
    def refuse_new_files!(patch)
      refuse!(git.patch_paths(target.worktree, patch: patch) - tracked.value)
    end

    # The command's result with no mutation applied. It runs once however many proofs need it, and a command that
    # fails here fails every one of them.
    def baseline(command)
      once = lock.synchronize { baselines[command] ||= Once.new(keep: [BaselineFailed]) { unmutated!(command) } }
      once.value.tap { |result| lock.synchronize { passed[command] = result } }
    end

    # The full check result of each command that passed on a clean checkout of the candidate, by command.
    def passed_baselines = lock.synchronize { passed.dup }

    private

    attr_reader :git, :checks, :target, :production, :subdir, :tracked, :baselines, :passed, :lock

    def run_mutation(patch, command:)
      git.at_commit(target.worktree, sha: target.candidate) do |tree|
        apply_mutation(tree, patch: patch)
        run(tree, command: command)
      end
    end

    # A patch can modify or undo a change left behind by a checkout hook.
    def apply_mutation(tree, patch:)
      before = git.changed_file_states(tree)
      git.apply(tree, patch: patch)
      changed = changed_paths(before, after: git.changed_file_states(tree))
      raise InvalidOutput, "mutation changed nothing" if changed.empty?
      refuse!(changed.reject(&production))
    end

    def changed_paths(before, after:)
      (before.keys | after.keys).select { |path| before.fetch(path, :unchanged) != after.fetch(path, :unchanged) }
    end

    def refuse!(outside)
      raise InvalidOutput, "mutation must change existing production source only: #{outside.join(', ')}" if outside.any?
    end

    def unmutated!(command)
      result = git.at_commit(target.worktree, sha: target.candidate) { |tree| run(tree, command: command) }
      return result if result["exit_code"].zero?
      raise BaselineFailed, "#{command.join(' ')} fails from a clean checkout with no mutation applied " \
                            "(exit #{result['exit_code']}): #{Command.tail(result['excerpt'])}"
    end

    def proof_result(baseline, mutation:)
      return mutation.merge("result" => "skipped", "baseline_skipped" => true) if skipped?(baseline)
      return mutation.merge("result" => "fail") unless mutation["exit_code"].zero?
      mutation.merge("result" => skipped?(mutation) ? "skipped" : "pass")
    end

    def skipped?(check) = Checks::TestSummary.skipped?(check)

    def run(tree, command:) = checks.run(Config::RepoLocation.workdir_for(tree, subdir: subdir), commands: [command]).first
  end
end
