# frozen_string_literal: true

require_relative "grader"
require_relative "workspace"

module Giraffe
  module Eval
    # Checks every pin without a model call: the commits resolve, the grade tests exist, and they run and fail at
    # base_sha and pass at solution_sha, so a pass in a live trial means something.
    class DryRun
      def initialize(source, grader:)
        @source, @grader = source, grader
      end

      def call(tasks) = tasks.map { |task| check(task) }

      private

      attr_reader :source, :grader

      def check(task)
        found = pins(task)
        found.merge!(grades(task)) if found.values_at("base_resolves", "solution_resolves", "tests_exist").all?
        {"task_id" => task.id, "base_sha" => task.base_sha}.merge(found, "verified" => verified?(found))
      end

      def pins(task)
        {"base_resolves" => source.commit?(task.base_sha), "solution_resolves" => source.commit?(task.solution_sha),
         "descends" => source.ancestor?(task.base_sha, of: task.solution_sha),
         "tests_exist" => task.grade_tests.all? { |path| source.file?(path, sha: task.solution_sha) }}
      end

      def grades(task)
        {"base_tests" => grade(task, sha: task.base_sha), "solution_tests" => grade(task, sha: task.solution_sha)}
      end

      def grade(task, sha:)
        Workspace.open(source, sha: sha) { |workspace| grader.outcome(workspace.repo, task: task) }
      end

      def verified?(found)
        found["descends"] && found["solution_tests"] == "passed" && found["base_tests"] == "failed"
      end
    end
  end
end
