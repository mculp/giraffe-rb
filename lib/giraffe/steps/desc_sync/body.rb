# frozen_string_literal: true

module Giraffe
  module Steps
    class DescSync < PostPublication
      # The managed-summary body bytes and their proof/evidence metadata.
      module Body
        private

        def description_key(diff_sha, evidence)
          key = [candidate, diff_sha, *proof_identity(evidence)]
          key << proof_fields["proof_sha256"] if attach_proof?
          effect_key("description", *key)
        end

        def proof_identity(evidence) = evidence.empty? ? [] : [Digest::SHA256.hexdigest(evidence)]

        def body_fields(diff, file, evidence, baseline)
          key = description_key(Digest::SHA256.hexdigest(diff), evidence)
          body, title = body_source(key, diff, baseline, file)
          body = apply_evidence(body, evidence)
          write_body(file, body)
          body_record(diff, body, title, key)
        end

        def body_source(key, diff, baseline, file)
          return saved_body(context.effect(key), file) if context.effect(key)
          baseline_body(baseline) || written_body(diff)
        end

        def baseline_body(baseline)
          return unless baseline
          path = File.join(context.run.directory, "pr-body.md")
          return unless File.file?(path)
          body = File.read(path)
          [body, baseline["title"]] if Digest::SHA256.hexdigest(body) == baseline["body_sha256"]
        end

        def write_body(file, body)
          File.write(file, body, mode: "w", perm: 0o600)
          body
        end

        def body_record(diff, body, title, key)
          saved = context.effect(key)
          proof = saved ? saved.slice("proof_sha256", "missing_clause_ids") : proof_fields
          {"diff_sha256" => Digest::SHA256.hexdigest(diff), "body_sha256" => Digest::SHA256.hexdigest(body), "title" => title}.merge(proof).merge(proof_candidate)
        end

        def proof_candidate = attach_proof? ? {"candidate_sha" => candidate} : {}
      end
    end
  end
end
