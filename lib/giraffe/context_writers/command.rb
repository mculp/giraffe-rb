# frozen_string_literal: true

require "json"
require_relative "../command"

module Giraffe
  module ContextWriters
    # Any other store, through a command the repository names. It reads the note as JSON on stdin and prints a JSON
    # object whose ref says where the note is.
    class Command
      KEYS = %w[argv].freeze

      def self.validate!(settings)
        argv = settings["argv"]
        valid = argv.is_a?(Array) && argv.any? && argv.all? { |arg| arg.is_a?(String) && !arg.include?("\0") }
        raise Error, "context_writer argv must be a non-empty argument array" unless valid
      end

      def initialize(settings, cwd:, command: Giraffe::Command.new)
        @argv, @cwd, @command = settings.fetch("argv"), cwd, command
      end

      def write(note)
        env = ENV.slice(*Giraffe::Command::PROJECT_ENV)
        result = parse(command.run!(argv, cwd: cwd, clean_env: true, env: env, input: JSON.generate(note.to_h)))
        raise Error, "the context_writer command must print a JSON object with a ref" unless result.is_a?(Hash) && result["ref"].is_a?(String)
        result.slice("ref", "url")
      end

      private

      attr_reader :argv, :cwd, :command

      def parse(out)
        JSON.parse(out)
      rescue JSON::ParserError
        nil
      end
    end
  end
end
