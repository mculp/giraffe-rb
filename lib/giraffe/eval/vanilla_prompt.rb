# frozen_string_literal: true

require "shellwords"

module Giraffe
  module Eval
    # The prompt given to a plain single-agent trial: the exact ticket text, standard developer guidance, and what
    # Giraffe's BUILD is told about checks (prompts/build.md and its repo_checks), so neither arm knows more.
    module VanillaPrompt
      GUIDANCE = <<~TEXT
        Instructions:
        - Reproduce the issue with a failing test or targeted command before editing production files.
        - Implement the fix cleanly with appropriate tests.
        - After your final edit, run targeted test files for changed code plus RuboCop and Sandi on changed files rather
          than the slow full `bin/test` suite. Never run the whole suite, whether through a full-suite runner or a command
          that globs or requires every test file: it can outlast this session and lose your work.
        - Avoid unrelated edits, temporary files, or lockfile churn.
        - Verify your changes cleanly before finishing and do not leave probe scripts behind.
      TEXT

      def self.build(task, checks: [])
        ["Task: #{task.title}", task.prompt, GUIDANCE, *listed(checks)].join("\n\n")
      end

      def self.listed(checks)
        return [] if checks.empty?
        ["The repository's checks, already limited to this ticket and to changed files:\n\n#{checks.map { |argv| "    #{Shellwords.join(argv)}\n" }.join}"]
      end
      private_class_method :listed
    end
  end
end
