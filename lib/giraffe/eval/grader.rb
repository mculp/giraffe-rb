# frozen_string_literal: true

require "fileutils"
require "rbconfig"
require_relative "../command"
require_relative "../errors"

module Giraffe
  module Eval
    # Puts the solution's tests over a candidate and runs them. They replace whatever the candidate wrote at
    # those paths, and get no credential from the environment.
    class Grader
      TIMEOUT = 60
      RAN = /[1-9]\d* runs, /

      def initialize(source, command: Command.new)
        @source, @command = source, command
      end

      def passed?(directory, task:)
        task.grade_tests.each { |path| overlay(directory, path: path, sha: task.solution_sha) }
        task.grade_tests.all? { |path| green?(directory, argv: task.test_argv(path, ruby: RbConfig.ruby)) }
      end

      private

      attr_reader :source, :command

      def overlay(directory, path:, sha:)
        target = File.join(directory, path)
        FileUtils.mkdir_p(File.dirname(target))
        FileUtils.rm_f(target)
        File.binwrite(target, source.file(path, sha: sha))
      end

      def green?(directory, argv:)
        env = ENV.slice(*Command::PROJECT_ENV).merge("GIT_CONFIG_GLOBAL" => "/dev/null")
        result = command.capture(argv, cwd: directory, env: env, clean_env: true, timeout: TIMEOUT)
        result["status"].zero? && result["stdout"].match?(RAN)
      rescue CommandLimit
        false
      end
    end
  end
end
