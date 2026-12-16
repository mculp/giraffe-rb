# frozen_string_literal: true

require "digest"
require "fileutils"
require_relative "post_publication"
require_relative "../pull_request_summary"
require_relative "../ui_proof"

module Giraffe
  module Steps
    # Brings the pull request's description in line with what was built. The body is edited only when the diff has
    # changed since the edit this run last made, and never twice for the same diff.
    class DescSync < PostPublication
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
        last = unchanged_baseline(diff_sha)
        return common_fields("unchanged").merge(description(last, false)) if last
        edit(diff, diff_sha)
      end

      def unchanged_baseline(diff_sha)
        return if context.effect(effect_key("description", candidate, diff_sha))
        baseline = last_edit || context.runtime.dig("description_baselines", published.dig("pull_request", "id"))
        baseline if baseline&.dig("diff_sha256") == diff_sha
      end

      def edit(diff, diff_sha)
        key = effect_key("description", candidate, diff_sha)
        file = File.join(context.run.directory, "pr-body-#{candidate}-#{diff_sha}.md")
        fields = body_fields(key, diff, diff_sha, file)
        result = once(key, {"effect" => "description"}.merge(fields)) { send_edit(file, fields) }
        common_fields(result["edited"] ? "edited" : "unchanged").merge(result)
      end

      def body_fields(key, diff, diff_sha, file)
        body, title = context.effect(key) ? saved_body(context.effect(key), file) : written_body(diff, file)
        {"diff_sha256" => diff_sha, "body_sha256" => Digest::SHA256.hexdigest(body), "title" => title}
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
      def written_body(diff, file)
        proof = UiProof.render(context, context.artifact("verification"), repo: repo)
        written, summary = PullRequestSummary.generate(context, diff, proof: proof)
        File.write(file, summary, mode: "w", perm: 0o600)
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
