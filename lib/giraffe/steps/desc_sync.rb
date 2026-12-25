# frozen_string_literal: true

require "digest"
require "fileutils"
require_relative "post_publication"
require_relative "../requirements"
require_relative "../workflows/step_tools"
require_relative "../pull_request_summary"
require_relative "desc_sync/proof_section"

module Giraffe
  module Steps
    # Brings the pull request's title and description in line with what was built. They are edited only when the diff has
    # changed since the edit this run last made, and never twice for the same diff.
    class DescSync < PostPublication
      # The proof section this step would write for the current candidate, read from the run's evidence. It makes no
      # outside call and records nothing, so a person can look at it before anything reaches the pull request.
      def preview(context)
        head = context.artifact_record("build_manifest").fetch("candidate_sha")
        build_proof(context, candidate: head).text
      end

      private

      # +title+ is the last one this run gave the pull request, and +begun+ one from an edit that was interrupted.
      DraftEdit = Data.define(:diff, :diff_sha256, :key, :file, :title, :begun) do
        def ours?(live) = [title, begun].compact.any? { |own| own.strip == live.strip }
      end
      private_constant :DraftEdit

      attr_reader :proof

      def desc_settings(step_context = context)
        step_context.run.workflow&.dig("settings", "DESC-SYNC") || {}
      end

      def attach_proof? = desc_settings["attach_proof"] == true

      def build_proof(step_context, candidate:)
        settings = desc_settings(step_context)
        ProofSection.new(step_context, candidate: candidate, sources: settings["evidence_sources"], format: settings.fetch("proof_format", "bullets"))
      end

      # What the saved record says about the proof, only when the option is on, so a default run records what it did before.
      def proof_fields
        return {} unless attach_proof?
        proof.fields
      end

      def perform
        outputs, rows = build_step_tools.run
        @proof = build_proof(context, candidate: candidate) if attach_proof?
        put_description(outputs) unless context.attempted_artifact("description")
        record_step_requirements(rows)
        context.finish
      end

      def build_step_tools
        Workflows::StepTools.new(context: context, node: "DESC-SYNC")
      end

      def put_description(outputs)
        context.put("description", content: sync(outputs), extra: attach_proof?, candidate: candidate, perspective: "external_service", covered: context.clause_ids)
      end

      def record_step_requirements(tool_rows)
        rows = Array(tool_rows) + (attach_proof? ? [proof_requirement] : [])
        context.record_requirements(rows) unless rows.empty?
      end

      def proof_requirement
        missing = proof.missing
        reason = "#{proof.rows.size - missing.size} of #{proof.rows.size} criteria have proof for head #{candidate}"
        reason += "; marked MISSING PROOF, not satisfied: #{missing.join(', ')}" unless missing.empty?
        Requirements.row("Every acceptance criterion is proven for this head or marked MISSING PROOF", met: true, reason: reason)
      end

      def sync(outputs)
        draft = draft_edit
        last = unchanged_baseline(draft)
        return common_fields("unchanged").merge(description(last, edited: false)) if last
        edit(draft, outputs: outputs)
      end

      def draft_edit
        diff = context.git.diff(worktree, base: context.base_sha)
        sha = Digest::SHA256.hexdigest(diff)
        file, key = File.join(context.run.directory, "pr-body-#{candidate}-#{sha}.md"), effect_key("description", candidate, sha)
        DraftEdit.new(diff: diff, diff_sha256: sha, key: key, file: file, title: baseline&.dig("title"), begun: context.effect(key)&.dig("title"))
      end

      # What this run last wrote to this pull request.
      def baseline = last_edit || context.runtime.dig("description_baselines", published.dig("pull_request", "id"))

      def unchanged_baseline(draft)
        return if context.effect(draft.key)
        return unless baseline&.dig("diff_sha256") == draft.diff_sha256
        return if attach_proof? && (baseline["candidate_sha"] != candidate || baseline["proof_sha256"] != proof_fields["proof_sha256"])
        baseline
      end

      def edit(draft, outputs:)
        fields = build_description_body.fields(draft, outputs: outputs, proof: (proof if attach_proof?)).merge(proof_candidate)
        result = once(draft.key, intent: {"effect" => "description"}.merge(fields)) { send_edit(draft, fields: fields) }
        common_fields(result["edited"] ? "edited" : "unchanged").merge(result)
      end

      def build_description_body
        DescriptionBody.new(context)
      end

      def proof_candidate = attach_proof? ? {"candidate_sha" => candidate} : {}

      # A title that this run did not give it is a person's. It stays, and is not recorded as this run's own.
      def send_edit(draft, fields:)
        live = context.github.description.read(repo: repo, pr_number: pr_number, candidate_sha: candidate)
        title = fields["title"] if draft.ours?(live.title)
        changes = {title: title || live.title, body: PullRequestSummary.replace(live.body, summary: File.read(draft.file))}.reject { |part, text| live.public_send(part) == text }
        update(**changes) unless changes.empty?
        fields.merge("edited" => changes.any?, "title" => title || draft.title)
      end

      def update(title: nil, body: nil)
        file = File.join(context.run.directory, "pr-body-edit.md")
        File.write(file, body, mode: "w", perm: 0o600) if body
        context.github.description.edit(repo: repo, pr_number: pr_number, title: title, body_file: (file if body))
      ensure
        FileUtils.rm_f(file) if file
      end

      def description(record, edited:)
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

require_relative "desc_sync/description_body"
