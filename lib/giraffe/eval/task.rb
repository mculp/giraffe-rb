# frozen_string_literal: true

require_relative "../errors"
require_relative "task_rules"

module Giraffe
  module Eval
    # One ticket pinned to a real commit: the model starts at base_sha, and grade_tests taken from solution_sha
    # say whether what it wrote solves the ticket. The model never sees solution_sha.
    Task = Data.define(:id, :title, :prompt, :base_sha, :solution_sha, :grade_tests, :max_cost_usd, :timeout_sec) do
      def self.from(row, defaults:)
        fields = defaults.merge(row.is_a?(Hash) ? row : {}).transform_keys(&:to_sym)
        TaskRules.check!(fields)
        new(**fields.slice(*members))
      end

      def ticket = {"id" => "EVAL-#{id}", "title" => title, "description" => prompt}
      def test_argv(path, ruby:) = [ruby, "-Ilib", "-Itests", path]
    end
  end
end
