# frozen_string_literal: true

require "digest"
require "fileutils"
require_relative "../../pull_request_summary"

module Giraffe
  module Steps
    class DescSync < PostPublication
      # Applies an edited summary to the pull request body, recording the latest edit for reuse.
      module BodyEdit
        private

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
end
