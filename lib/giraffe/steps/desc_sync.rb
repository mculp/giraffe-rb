# frozen_string_literal: true

require "digest"
require "fileutils"
require_relative "post_publication"
require_relative "../pull_request_summary"
require_relative "desc_sync/evidence"

module Giraffe
  module Steps
    # Brings the pull request's description in line with what was built. The body is edited only when the diff has
    # changed since the edit this run last made, and never twice for the same diff.
    class DescSync < PostPublication
      include Evidence

      private

      def perform
        saved = context.attempted_artifact("description")
        content = saved || sync
        context.put("description", content, candidate: candidate, perspective: "external_service", covered: context.clause_ids) unless saved
        context.finish
      end

      def sync
        diff = context.git.diff(worktree, context.base_sha)
        diff_sha = Digest::SHA256.hexdigest(diff)
        proof = evidence_section
        unchanged_result(diff_sha, proof) || edit(diff, diff_sha, proof, unchanged_baseline(diff_sha))
      end

      def unchanged_result(diff_sha, proof)
        last = unchanged_baseline(diff_sha)
        return unless last && proof.empty?
        common_fields("unchanged").merge(description(last, false))
      end

      def unchanged_baseline(diff_sha)
        return if context.effect(effect_key("description", candidate, diff_sha))
        baseline = last_edit || context.runtime.dig("description_baselines", published.dig("pull_request", "id"))
        baseline if baseline&.dig("diff_sha256") == diff_sha
      end

      def edit(diff, diff_sha, proof, baseline)
        key = description_key(diff, proof)
        file = File.join(context.run.directory, "pr-body-#{candidate}-#{diff_sha}.md")
        fields = body_fields(diff, file, proof, baseline)
        result = once(key, {"effect" => "description"}.merge(fields)) { send_edit(file, fields) }
        common_fields(result["edited"] ? "edited" : "unchanged").merge(result)
      end

      def description_key(diff, proof)
        effect_key("description", candidate, Digest::SHA256.hexdigest(diff), *proof_identity(proof))
      end

      def proof_identity(proof) = proof.empty? ? [] : [Digest::SHA256.hexdigest(proof)]

      def body_fields(diff, file, proof, baseline)
        body, title = body_source(description_key(diff, proof), diff, baseline, file)
        body = apply_evidence(body, proof)
        File.write(file, body, mode: "w", perm: 0o600)
        {"diff_sha256" => Digest::SHA256.hexdigest(diff), "body_sha256" => Digest::SHA256.hexdigest(body), "title" => title}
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
        written, summary = PullRequestSummary.generate(context, diff)
        [summary, written.fetch("title")]
      end

      def saved_body(record, file)
        body = File.read(file)
        raise Error, "the saved description body no longer matches its recorded intent" unless Digest::SHA256.hexdigest(body) == record["body_sha256"]
        [body, record["title"]]
      end

      def description(record, edited)
        {"diff_sha256" => record["diff_sha256"], "body_sha256" => record["body_sha256"], "edited" => edited, "title" => record["title"]}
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
