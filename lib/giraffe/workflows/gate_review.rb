# frozen_string_literal: true

require_relative "skipped_inputs"

module Giraffe
  module Workflows
    # What a review gate does. It reads through the Gate it is mixed into: services, context, node and record, and
    # the gate's own fail_gate and note.
    module GateReview
      private

      def review
        services.model.begin_attempt(record["attempt_id"], options: node)
        result = context.ask("review", inputs: review_inputs, unit: node["id"])
        blockers = note(result)["findings"].select { |item| item["severity"] == "blocking" }
        fail_gate(review_failure(blockers)) unless blockers.empty?
        "No blocking findings"
      end

      # The operator sees where to start, without publishing review prose,
      # absolute paths or names that are absent from this candidate's diff.
      def review_failure(blockers)
        summary = blockers.one? ? "1 blocking finding" : "#{blockers.size} blocking findings"
        files = blockers.map { |item| item.fetch("file") } & changed_paths
        files.empty? ? summary : "#{summary} in #{files.first(3).join(', ')}"
      end

      def changed_paths
        names = context.git.call(context.worktree, "diff", "--name-only", "-z", "#{context.base_sha}...HEAD", "--")
        names.split("\0").select { |name| name.match?(/\A[\p{L}\p{N}._\/ -]{1,100}\z/) && !PrGraph::ContentScan.violation(name, name) }
      end

      def review_inputs
        plan = SkippedInputs.artifact(context, family: "implementation_plan", stage: "PLAN")
        {"plan" => plan, "diff" => context.git.diff(context.worktree, base: context.base_sha),
         "checks" => context.artifact("build_manifest")["checks"], "candidate_sha" => record["candidate_sha"]}.compact
      end
    end
  end
end
