# frozen_string_literal: true

require "fileutils"
require "rbconfig"
require_relative "../checks"
require_relative "verdict"

module Giraffe
  module Eval
    # Puts the solution's tests over a candidate and runs them as Giraffe runs checks: no credential in the
    # environment and, unless told otherwise, in the macOS sandbox, because they execute what a model wrote.
    class Grader
      TIMEOUT = 60

      def initialize(source, sandbox: true)
        @source = source
        @checks = Checks.new({"sandbox_checks" => sandbox, "check_timeout" => TIMEOUT})
      end

      # "passed", "failed" (tests ran and some did not pass) or "inconclusive" (no such evidence either way).
      def outcome(directory, task:)
        task.grade_tests.each { |path| overlay(directory, path: path, sha: task.solution_sha) }
        commands = task.grade_tests.map { |path| task.test_argv(path, ruby: RbConfig.ruby) }
        Verdict.of(checks.run(directory, commands: commands))
      end

      private

      attr_reader :source, :checks

      def overlay(directory, path:, sha:)
        target = File.join(directory, path)
        FileUtils.mkdir_p(File.dirname(target))
        FileUtils.rm_f(target)
        File.binwrite(target, source.file(path, sha: sha))
      end
    end
  end
end
