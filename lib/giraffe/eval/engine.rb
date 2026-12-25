# frozen_string_literal: true

require "json"
require "rbconfig"
require_relative "../command"
require_relative "../errors"

module Giraffe
  module Eval
    # Starts one Giraffe run of a ticket through this checkout's bin/giraffe, in a process group that ends with
    # the call, so a timed-out run leaves nothing running.
    class Engine
      BIN = File.expand_path("../../../bin/giraffe", __dir__)
      # The run enforces the timeout between steps; this much later the bench stops it.
      GRACE = 30

      def initialize(command: Command.new)
        @command = command
      end

      # Returns how the process ended: nil, "timeout" or the tail of its error. +env+ is added to this process's own.
      def start(settings, ticket:, directory:, env: {})
        config = write(directory, name: "config.json", data: settings)
        file = write(directory, name: "ticket.json", data: ticket)
        launch(["start", "--config", config, "--ticket-file", file], cwd: directory, env: env, timeout: settings.fetch("max_run_seconds") + GRACE)
      end

      private

      attr_reader :command

      def write(directory, name:, data:)
        path = File.join(directory, name)
        File.write(path, JSON.generate(data))
        path
      end

      def launch(args, **options)
        result = command.capture([RbConfig.ruby, BIN, *args], **options)
        Command.tail(result["stderr"]) unless result["status"].zero?
      rescue CommandLimit
        "timeout"
      end
    end
  end
end
