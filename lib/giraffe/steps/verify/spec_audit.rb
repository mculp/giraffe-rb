# frozen_string_literal: true

require "open3"
require_relative "../../mutation_runner"
require_relative "../../proof_concurrency"
require_relative "../../workflows/skipped_inputs"
require_relative "../../../../scripts/spec_audit_contract"
require_relative "mutation_proofs"
require_relative "spec_command"

module Giraffe
  module Steps
    class Verify
      # The model's audit of the specs a candidate adds or changes, with each mutation it proposes proved by running it.
      class SpecAudit
        def initialize(context, candidate:, concurrency: ProofConcurrency::MAX, changed_paths: PrGraph::SpecAuditContract.method(:changed_spec_paths))
          @context, @candidate, @concurrency, @changed_paths = context, candidate, concurrency, changed_paths
        end

        # The spec audit section, and beside it the full command results: the shared contract consumes its fixed
        # fields, so those results are not reported as model-authored mutation verdicts.
        def call
          section = {"candidate_sha" => candidate, "base_sha" => context.base_sha, "specs" => []}
          return section, [] if paths.empty?
          audited_section(section)
        end

        # Runs the block while the model already works on this audit, where the runner can make two calls at once. Only the
        # model call overlaps the block: `call` proves the mutations, so none runs before the block asks for it.
        def alongside(&)
          return yield unless context.services.model.concurrent? && paths.any?
          context.alongside("spec_audit", inputs: inputs, &)
        end

        # What the proofs so far already ran on a clean checkout of the candidate, by command.
        def candidate_baselines = runner.passed_baselines

        private

        attr_reader :context, :candidate, :concurrency, :changed_paths

        # Each accept invocation leaves its outcome, so a patch refusal that follows a non-patch one can be told apart.
        # One extra ask only when a patch refusal follows a non-patch one: Model's own retry covers the rest. A refusal
        # before accept ran (schema-invalid output) leaves only :patch, but it cost a paid call, which Model counts for
        # this ask alone; a replayed kept output leaves the same :patch and cost none.
        def audited_section(section)
          ask(section)
        rescue PatchRejected
          raise unless after_non_patch_refusal?
          ask(section, retry_refused: false)
        end

        def after_non_patch_refusal?
          outcomes == [:refused, :patch] || (outcomes == [:patch] && context.paid_calls == 2)
        end

        def outcomes = @outcomes ||= []

        def ask(section, **scope)
          context.ask("spec_audit", inputs: inputs, **scope) { |output| record { accept(section, specs: output.fetch("specs")) } }
        end

        def record
          yield.tap { outcomes << :accepted }
        rescue PatchRejected
          outcomes << :patch and raise
        rescue RefusableOutput, PrGraph::ContentError
          outcomes << :refused and raise
        end

        def paths = @paths ||= changed_paths.call(context.worktree, base_sha: context.base_sha, candidate: candidate)

        def production_files
          @production_files ||= detect_production_files
        end

        def detect_production_files
          return [] unless context.base_sha != candidate && File.directory?(context.worktree)
          out, _err, status = Open3.capture3("git", "-C", context.worktree, "diff", "--name-only", "-z", "--diff-filter=AMR", context.base_sha, candidate, binmode: true)
          return [] unless status.success?
          utf8_production_paths(out)
        end

        def utf8_production_paths(raw)
          raw.split("\0".b).filter_map do |bytes|
            path = bytes.dup.force_encoding(Encoding::UTF_8)
            path if path.valid_encoding? && PrGraph::SpecAuditContract.production_source?(path, root: context.worktree)
          end.sort
        end

        def inputs
          test_plan = Workflows::SkippedInputs.artifact(context, family: "test_plan", stage: "PLAN")
          {"test_plan" => test_plan, "diff" => context.git.diff(context.worktree, base: context.base_sha),
           "changed_specs" => paths, "production_files" => production_files}.compact
        end

        # Inside the model call, so that a spec the audit cannot stand behind is refused and asked again.
        def accept(section, specs:)
          context.spec_audit_contract.validate_proposal!(specs, candidate_sha: section["candidate_sha"], base_sha: context.base_sha, spec_paths: paths)
          proofs = prove(specs)
          audit = section.merge("specs" => specs.zip(proofs).map { |spec, proof| audited(spec, proof: proof) })
          context.spec_audit_contract.validate_shape!({"spec_audit" => audit}, candidate_sha: candidate, base_sha: context.base_sha, spec_paths: paths)
          [audit, proofs]
        end

        # What the audit records of a spec: a mutation it still passes under is one it did not catch.
        def audited(spec, proof:)
          spec.slice("ref", "behavior").merge("classes" => spec.fetch("classes") - ["passes_without_change"],
                                            "mutation" => {"change" => spec.fetch("patch"), "result" => proof.fetch("result")})
        end

        def prove(specs)
          MutationProofs.new(runner: runner, worktree: context.worktree, paths: paths, spec_command: spec_command, concurrency: concurrency).call(specs)
        end

        # One for the whole audit, so a spec that passed unmutated is not run that way again if the model is asked again.
        def runner
          @runner ||= begin
            target = MutationRunner::Target.new(worktree: context.worktree, candidate: candidate)
            MutationRunner.new(git: context.git, checks: context.checks, target: target, subdir: context.run.config["repo_subdir"])
          end
        end

        # The context has no reader for the configuration, so it comes from the run, as the mixins read it.
        def spec_command = SpecCommand.new(context.run.config["spec_command"], subdir: context.run.config["repo_subdir"])
      end
    end
  end
end
