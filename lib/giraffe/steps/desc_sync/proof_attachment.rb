# frozen_string_literal: true

require "digest"
require_relative "../../requirements"
require_relative "proof_section"

module Giraffe
  module Steps
    class DescSync < PostPublication
      # The proof section this step would write for the current candidate, read from the run's evidence. It makes no
      # outside call and records nothing, so a person can look at it before anything reaches the pull request.
      module ProofAttachment
        def preview(context)
          @context = context
          @candidate = context.artifact_record("build_manifest").fetch("candidate_sha")
          proof.text
        end

        private

        def desc_settings = context.run.workflow&.dig("settings", "DESC-SYNC") || {}
        def attach_proof? = desc_settings["attach_proof"] == true

        def proof
          @proof ||= ProofSection.new(context, candidate, sources: desc_settings["evidence_sources"], format: desc_settings["proof_format"])
        end

        # What the saved record says about the proof, only when the option is on, so a default run records what it did before.
        def proof_fields
          return {} unless attach_proof?
          {"proof_sha256" => Digest::SHA256.hexdigest(proof.text), "missing_clause_ids" => proof.missing}
        end

        def record_step_requirements
          rows = Array(@tool_rows) + (attach_proof? ? [proof_requirement] : [])
          context.record_requirements(rows) unless rows.empty?
        end

        def proof_requirement
          missing = proof.missing
          reason = "#{proof.rows.size - missing.size} of #{proof.rows.size} criteria have proof for head #{candidate}"
          reason += "; marked MISSING PROOF, not satisfied: #{missing.join(', ')}" unless missing.empty?
          Requirements.row("Every acceptance criterion is proven for this head or marked MISSING PROOF", true, reason)
        end

        def proof_section = attach_proof? ? proof.text : ""
        def proof_candidate = attach_proof? ? {"candidate_sha" => candidate} : {}
      end
    end
  end
end
