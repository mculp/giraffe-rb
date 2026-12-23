# frozen_string_literal: true

module Giraffe
  module Eval
    # The prompt given to a plain single-agent trial: the exact ticket text plus standard developer guidance.
    module VanillaPrompt
      GUIDANCE = <<~TEXT
        Instructions:
        - Reproduce the issue with a failing test or targeted command before editing production files.
        - Implement the fix cleanly with appropriate tests.
        - Run the relevant tests, RuboCop, and Sandi after your final edit to confirm everything passes.
        - Avoid unrelated edits, temporary files, or lockfile churn.
        - Verify your changes cleanly before finishing and do not leave probe scripts behind.
      TEXT

      def self.build(task)
        "Task: #{task.title}\n\n#{task.prompt}\n\n#{GUIDANCE}"
      end
    end
  end
end
