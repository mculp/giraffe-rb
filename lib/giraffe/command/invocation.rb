# frozen_string_literal: true

require_relative "../errors"

module Giraffe
  class Command
    # What one run of a command needs, so that what carries it out is handed one thing instead of seven.
    Invocation = Data.define(:argv, :cwd, :env, :timeout, :input, :clean_env, :limit) do
      DEFAULTS = {env: {}, timeout: 600, input: nil, clean_env: false, limit: 2_000_000}.freeze

      def self.build(argv:, cwd:, **options)
        raise Error, "command must be a nonempty argument array" unless valid_argv?(argv)
        new(argv: argv, cwd: cwd, **DEFAULTS.merge(options))
      end

      def self.valid_argv?(argv) = argv.is_a?(Array) && argv.any? && argv.all?(String)

      # The program and its first argument: enough for an error to say which command it means, without the rest
      # of a long argument list.
      def label = argv.first(2).join(" ")

      # A lone string is a shell command to Open3. Name the executable explicitly in that case.
      def popen3_args
        options = {chdir: cwd, pgroup: true, unsetenv_others: clean_env}
        argv.one? ? [env, [argv.first, argv.first], options] : [env, *argv, options]
      end
    end
  end
end
