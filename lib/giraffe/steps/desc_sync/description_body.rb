# frozen_string_literal: true

require "digest"
require_relative "../../pull_request_summary"

module Giraffe
  module Steps
    class DescSync
      # Builds PR description fields and reuses or stores the generated body outside the worktree for recovery.
      class DescriptionBody
        def initialize(context)
          @context = context
        end

        def fields(draft, outputs:, proof:)
          saved = context.effect(draft.key)
          body, title = saved ? saved_body(saved, file: draft.file) : written_body(draft, outputs: outputs, proof: proof)
          evidence = saved ? saved.slice("proof_sha256", "missing_clause_ids") : proof_fields(proof)
          {"diff_sha256" => draft.diff_sha256, "body_sha256" => Digest::SHA256.hexdigest(body), "title" => title}.merge(evidence)
        end

        private

        attr_reader :context

        def proof_fields(proof)
          proof ? proof.fields : {}
        end

        def written_body(draft, outputs:, proof:)
          extra = {"current_title" => draft.title, "tool_outputs" => outputs}.reject { |_name, value| value.nil? || value.empty? }
          written, summary = PullRequestSummary.generate(context, diff: draft.diff, proof: proof&.text, extra: extra)
          File.write(draft.file, summary, mode: "w", perm: 0o600)
          [summary, written.fetch("title")]
        end

        def saved_body(record, file:)
          body = File.read(file)
          raise Error, "the saved description body no longer matches its recorded intent" unless Digest::SHA256.hexdigest(body) == record["body_sha256"]
          [body, record["title"]]
        end
      end

      private_constant :DescriptionBody
    end
  end
end
