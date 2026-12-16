# frozen_string_literal: true

require_relative "post_publication"

module Giraffe
  module Steps
    # Runs the proof command the repository or the ticket named, against the candidate that is on the pull request. With
    # none named the schedule skips this step and records why; started anyway, it refuses.
    class Validate < PostPublication
      private

      def perform
        prerequisite_met?
        content = context.attempted_artifact("validation") || record_proof
        return context.finish if content.fetch("status") == "passed"
        fail_red("The proof command failed (exit #{content['exit_code']}): #{content['excerpt']}", cause: [content["command"], content["exit_code"]])
      end

      def record_proof
        content = prove
        context.put("validation", content: content, candidate: candidate, perspective: "automated_check", covered: context.clause_ids)
        content
      end

      def prove
        command = conditions.proof_command(context)
        result = context.read_only_checks([command]).first
        exit_code = result.fetch("exit_code")
        common_fields(exit_code.zero? ? "passed" : "failed").merge("command" => command, "exit_code" => exit_code,
                                                                  "excerpt" => proof_excerpt(result))
      end

      def proof_excerpt(result)
        excerpt = result.fetch("excerpt").to_s
        excerpt[-2000..] || excerpt
      end
    end
  end
end
