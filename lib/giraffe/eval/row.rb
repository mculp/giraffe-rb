# frozen_string_literal: true

module Giraffe
  module Eval
    # What one (task, arm) trial came to, including deterministic discrete step-compliance results.
    Row = Data.define(:task_id, :side, :arm, :passed, :held_out_tests_passed, :cleanly_compliant,
                      :skipped_steps, :skipped_steps_count, :reproduced_before_fix, :ran_tests_after_final_edit,
                      :ran_lint_or_style, :rubocop_clean, :rubocop_offenses, :sandi_clean, :sandi_offenses,
                      :base_tests_clean, :scope_clean, :changed_files_count, :unexpected_files,
                      :status, :settled_usd, :reserved_usd, :model_calls,
                      :wall_seconds, :verify_attempts, :refusals, :error) do
      const_set(:EMPTY, {passed: false, held_out_tests_passed: false, cleanly_compliant: false,
                         skipped_steps: [], skipped_steps_count: 0,
                         reproduced_before_fix: false, ran_tests_after_final_edit: false, ran_lint_or_style: false,
                         rubocop_clean: false, rubocop_offenses: 0, sandi_clean: false, sandi_offenses: 0,
                         base_tests_clean: false, scope_clean: false, changed_files_count: 0, unexpected_files: [],
                         status: "not_started", settled_usd: 0.0, reserved_usd: 0.0, model_calls: 0,
                         wall_seconds: 0.0, verify_attempts: 0, refusals: 0, error: nil}.freeze)

      def self.build(**fields) = new(**self::EMPTY, **fields)

      def cost_usd = (settled_usd + reserved_usd).round(8)
      # Solved the task, and the run itself got there: a stopped run can leave a candidate that happens to pass.
      def verified_and_passed = passed && status == "verified"
      # Whether this says anything about the arm: a trial that never produced a run does not.
      def compared? = !%w[skipped_budget not_started error].include?(status)
    end
  end
end
