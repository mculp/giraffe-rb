# frozen_string_literal: true

require "digest"
require_relative "post_publication"
require_relative "../workflows/step_tools"
require_relative "../pull_request_summary"
require_relative "../ui_proof"
require_relative "desc_sync/body_edit"
require_relative "desc_sync/evidence"
require_relative "desc_sync/proof_attachment"

module Giraffe
  module Steps
    # Brings the pull request's description in line with what was built. The body is edited only when the diff has
    # changed since the edit this run last made, and never twice for the same diff.
    class DescSync < PostPublication
      include BodyEdit
      include Evidence
      include ProofAttachment

      private

      def perform
        @tool_outputs, @tool_rows = Workflows::StepTools.new(context, "DESC-SYNC").run
        put_description unless context.attempted_artifact("description")
        record_step_requirements
        context.finish
      end

      def put_description
        context.put("description", sync, extra: attach_proof?, candidate: candidate, perspective: "external_service", covered: context.clause_ids)
      end

      def sync
        diff = context.git.diff(worktree, context.base_sha)
        diff_sha = Digest::SHA256.hexdigest(diff)
        evidence = evidence_section
        unchanged_result(diff_sha, evidence) || edit(diff, diff_sha, evidence, unchanged_baseline(diff_sha))
      end

      def unchanged_result(diff_sha, evidence)
        last = unchanged_baseline(diff_sha)
        return unless last && evidence.empty?
        common_fields("unchanged").merge(description(last, false))
      end

      def unchanged_baseline(diff_sha)
        return if context.effect(effect_key("description", candidate, diff_sha))
        baseline = last_edit || context.runtime.dig("description_baselines", published.dig("pull_request", "id"))
        return unless baseline&.dig("diff_sha256") == diff_sha
        return if attach_proof? && (baseline["candidate_sha"] != candidate || baseline["proof_sha256"] != proof_fields["proof_sha256"])
        baseline
      end

      def edit(diff, diff_sha, evidence, baseline)
        key = description_key(diff, evidence)
        file = File.join(context.run.directory, "pr-body-#{candidate}-#{diff_sha}.md")
        fields = body_fields(diff, file, evidence, baseline)
        result = once(key, {"effect" => "description"}.merge(fields)) { send_edit(file, fields) }
        common_fields(result["edited"] ? "edited" : "unchanged").merge(result)
      end

      def description_key(diff, evidence)
        effect_key("description", candidate, Digest::SHA256.hexdigest(diff), *proof_identity(evidence, proof_section))
      end

      def proof_identity(evidence, proof_section)
        [evidence, proof_section].reject(&:empty?).map { |text| Digest::SHA256.hexdigest(text) }
      end

      def body_fields(diff, file, evidence, baseline)
        key = description_key(diff, evidence)
        body, title = body_source(key, diff, baseline, file)
        fields = write_body(file, apply_evidence(body, evidence), diff, key)
        fields.merge("title" => title)
      end

      def write_body(file, body, diff, key)
        File.write(file, body, mode: "w", perm: 0o600)
        proof = context.effect(key)&.slice("proof_sha256", "missing_clause_ids", "candidate_sha") || proof_fields.merge(proof_candidate)
        {"diff_sha256" => Digest::SHA256.hexdigest(diff), "body_sha256" => Digest::SHA256.hexdigest(body)}.merge(proof)
      end

      def body_source(key, diff, baseline, file)
        return saved_body(context.effect(key), file) if context.effect(key)
        baseline_body(baseline) || written_body(diff)
      end

      def baseline_body(baseline)
        return unless reusable_baseline?(baseline)
        path = File.join(context.run.directory, "pr-body.md")
        return unless File.file?(path)
        saved_baseline(File.read(path), baseline)
      end

      def reusable_baseline?(baseline)
        return false unless baseline
        return true unless attach_proof?
        baseline["candidate_sha"] == candidate && baseline["proof_sha256"] == proof_fields["proof_sha256"]
      end

      def saved_baseline(body, baseline)
        [body, baseline["title"]] if Digest::SHA256.hexdigest(body) == baseline["body_sha256"]
      end

      # The body is generated once and saved before the intent is recorded, so a replay edits with the same bytes.
      def written_body(diff)
        generated_proof = UiProof.with_evidence(context, repo, proof: (proof.text if attach_proof?))
        written, summary = PullRequestSummary.generate(context, diff, proof: generated_proof, tool_outputs: @tool_outputs)
        [summary, written.fetch("title")]
      end

      def saved_body(record, file)
        body = File.read(file)
        raise Error, "the saved description body no longer matches its recorded intent" unless Digest::SHA256.hexdigest(body) == record["body_sha256"]
        [body, record["title"]]
      end

    end
  end
end
