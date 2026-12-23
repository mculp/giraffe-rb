# frozen_string_literal: true

require "fileutils"
require "rbconfig"
require "tmpdir"
require_relative "../checks"
require_relative "verdict"

module Giraffe
  module Eval
    # Puts the solution's tests over a candidate and runs them as Giraffe runs checks: no credential in the
    # environment and, unless told otherwise, in the macOS sandbox, because they execute what a model wrote.
    class Grader
      TIMEOUT = 60
      # The operator's git settings, credential helpers among them, are not the candidate's to use.
      NO_GIT_SETTINGS = {"GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1"}.freeze

      def self.checks(sandbox) = Checks.new({"sandbox_checks" => sandbox, "check_timeout" => TIMEOUT, "check_env" => NO_GIT_SETTINGS})

      def initialize(source, sandbox: true, checks: Grader.checks(sandbox))
        @source, @checks = source, checks
      end

      # Raises before anything is spent if this host cannot grade as asked.
      def ready!
        status = checks.run(Dir.tmpdir, commands: [["/usr/bin/true"]]).first.fetch("exit_code")
        refuse("the sandbox exited #{status}") unless status.zero?
      rescue Error => e
        refuse(e.message)
      end

      # "passed", "failed" (tests ran and some did not pass) or "inconclusive" (no such evidence either way).
      def outcome(directory, task:)
        task.grade_tests.each { |path| overlay(directory, path: path, sha: task.solution_sha) }
        commands = task.grade_tests.map { |path| task.test_argv(path, ruby: RbConfig.ruby) }
        Verdict.of(checks.run(directory, commands: commands))
      end

      private

      attr_reader :source, :checks

      def refuse(reason)
        raise Error, reason if reason.include?("--unsandboxed-grading")
        raise Error, "cannot grade in the sandbox (#{reason}); on a disposable machine, pass --unsandboxed-grading"
      end

      def overlay(directory, path:, sha:)
        target = File.join(directory, path)
        FileUtils.mkdir_p(File.dirname(target))
        FileUtils.rm_f(target)
        File.binwrite(target, source.file(path, sha: sha))
      end
    end
  end
end
