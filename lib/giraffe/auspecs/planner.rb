# frozen_string_literal: true

require_relative "../command"
require_relative "fallback"

module Giraffe
  module Auspecs
    # Runs the Auspecs command line and returns what it printed. It gets no credentials from the caller's environment.
    class Planner
      # The command's name today, then the one it had before it was renamed.
      NAMES = %w[auspecs auspex].freeze
      # The Node variables Auspecs allows. Any other can change what a test loads.
      HARMLESS_NODE = %w[NODE_ENV NODE_TEST_CONTEXT].freeze

      def initialize(argv, timeout:, command:)
        @argv, @timeout, @command = argv, timeout, command
      end

      def call(arguments, cwd:)
        refuse_node_overrides!
        result = capture([*program, *arguments], cwd: cwd)
        return result["stdout"] if result["status"].zero?
        raise Fallback.build("planner_failed", detail: "exit #{result['status']} #{result['stderr'].strip.lines.first}".gsub(cwd, "."))
      end

      private

      attr_reader :argv, :timeout, :command

      # The test runner inherits these but the planner does not, so its plan would not account for them.
      def refuse_node_overrides!
        names = ENV.reject { |_, value| value.empty? }.keys.grep(/\ANODE_/i) - HARMLESS_NODE
        raise Fallback.build("node_overrides", detail: "#{names.join(', ')} can change what tests load") if names.any?
      end

      def capture(full_argv, cwd:)
        command.capture(full_argv, cwd: cwd, env: environment, clean_env: true, timeout: timeout)
      rescue CommandLimit => error
        raise Fallback.build("planner_limit", detail: error.message[/timed out after .*|output exceeds .*/])
      rescue SystemCallError
        raise unavailable
      end

      def program = argv.empty? ? [installed] : argv
      def installed = NAMES.find { |name| on_path?(name) } || raise(unavailable)

      def on_path?(name)
        environment.fetch("PATH", "").split(File::PATH_SEPARATOR).any? do |directory|
          path = File.join(directory, name)
          File.file?(path) && File.executable?(path)
        end
      end

      def environment = ENV.slice(*Command::PROJECT_ENV)
      def unavailable = Fallback.build("planner_unavailable", detail: "the Auspecs command could not be started")
    end
  end
end
