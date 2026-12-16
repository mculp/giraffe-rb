# frozen_string_literal: true

require "digest"
require "fileutils"
require_relative "post_publication"
require_relative "../requirements"
require_relative "../workflows/step_tools"
require_relative "../pull_request_summary"
require_relative "desc_sync/evidence"
require_relative "desc_sync/body"
require_relative "desc_sync/proof_section"

module Giraffe
  module Steps
    # Brings the pull request's description in line with what was built. The body is edited only when the diff has
    # changed since the edit this run last made, and never twice for the same diff.
    class DescSync < PostPublication
      include Evidence
      include Body

      # The proof section this step would write for the current candidate, read from the run's evidence. It makes no
      # outside call and records nothing, so a person can look at it before anything reaches the pull request.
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

      def perform
        @tool_outputs, @tool_rows = Workflows::StepTools.new(context, "DESC-SYNC").run
        put_description unless context.attempted_artifact("description")
        record_step_requirements
        context.finish
      end

      def put_description
        context.put("description", sync, extra: attach_proof?, candidate: candidate, perspective: "external_service", covered: context.clause_ids)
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

      def sync
        diff = context.git.diff(worktree, context.base_sha)
        diff_sha = Digest::SHA256.hexdigest(diff)
        evidence = evidence_section
        unchanged_result(diff_sha, evidence) || edit(diff, diff_sha, evidence, unchanged_baseline(diff_sha, evidence))
      end

      def unchanged_result(diff_sha, evidence)
        last = unchanged_baseline(diff_sha, evidence)
        return unless last && evidence.empty?
        common_fields("unchanged").merge(description(last, false))
      end

      def unchanged_baseline(diff_sha, evidence)
        return if context.effect(description_key(diff_sha, evidence))
        baseline = last_edit || context.runtime.dig("description_baselines", published.dig("pull_request", "id"))
        return unless baseline&.dig("diff_sha256") == diff_sha
        return if attach_proof? && (baseline["candidate_sha"] != candidate || baseline["proof_sha256"] != proof_fields["proof_sha256"])
        baseline
      end

      def edit(diff, diff_sha, evidence, baseline)
        key = description_key(diff_sha, evidence)
        file = File.join(context.run.directory, "pr-body-#{candidate}-#{diff_sha}.md")
        fields = body_fields(diff, file, evidence, baseline)
        result = once(key, {"effect" => "description"}.merge(fields)) { send_edit(file, fields) }
        common_fields(result["edited"] ? "edited" : "unchanged").merge(result)
      end

      def send_edit(file, fields)
        body = context.github.read_pr_body(repo: repo, pr_number: pr_number, candidate_sha: candidate)
        updated = PullRequestSummary.replace(body, File.read(file))
        update_body(updated) unless updated == body
        fields.merge("edited" => updated != body)
      end

      def update_body(body)
        file = File.join(context.run.directory, "pr-body-edit.md")
        File.write(file, body, mode: "w", perm: 0o600)
        context.github.edit_pr_body(repo: repo, pr_number: pr_number, body_file: file)
      ensure
        FileUtils.rm_f(file) if file
      end

      # The body is generated once and saved before the intent is recorded, so a replay edits with the same bytes.
      def written_body(diff)
        written, summary = PullRequestSummary.generate(context, diff, proof: (proof.text if attach_proof?), tool_outputs: @tool_outputs)
        [summary, written.fetch("title")]
      end

      def saved_body(record, file)
        body = File.read(file)
        raise Error, "the saved description body no longer matches its recorded intent" unless Digest::SHA256.hexdigest(body) == record["body_sha256"]
        [body, record["title"]]
      end

      def description(record, edited)
        {"diff_sha256" => record["diff_sha256"], "body_sha256" => record["body_sha256"], "edited" => edited, "title" => record["title"]}.merge(record.slice("proof_sha256", "missing_clause_ids"))
      end

      # The latest edit this run recorded to this pull request.
      def last_edit
        edits = context.run.state.fetch("runtime").fetch("effects", {}).values.select do |record|
          record["effect"] == "description" && record["status"] == "done" && record["pull_request_id"] == published.dig("pull_request", "id")
        end
        edits.last&.fetch("result")
      end
    end
  end
end
