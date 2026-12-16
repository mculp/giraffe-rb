# frozen_string_literal: true

require "tempfile"

module Giraffe
  module Backends
    class TemperCalls
      def initialize(cli: PrGraph::TemperCli.new, backoff: [1, 5, 25], sleeper: nil)
        @cli, @backoff = cli, backoff
        @sleeper = sleeper || method(:sleep)
      end

      def call(*args)
        with_retry(args, attempts: (1..).each)
      end

      def once(*args) = cli.call(*args)

      # Every retry of a write uses the same file.
      def with_file(text)
        Tempfile.create("pr-graph-store") do |handle|
          handle.write(text)
          handle.flush
          yield handle.path
        end
      end

      def failure(message, raw:)
        Temper::Failure.new(message, SyncFailure.classify(raw))
      end

      private

      attr_reader :cli, :backoff, :sleeper

      def with_retry(args, attempts:)
        once(*args)
      rescue PrGraph::TemperCli::Error => error
        wait_to_retry(attempts.next, error: error, command: args.first(2).join(" "))
        retry
      end

      def wait_to_retry(attempts, error:, command:)
        delay = backoff[attempts - 1]
        raise exhausted(attempts, error: error, command: command) unless delay
        sleeper.call(delay)
      end

      def exhausted(attempts, error:, command:)
        failure("temper #{command} failed after #{attempts} attempts: #{SyncFailure.redact(error.message)}", raw: error.message)
      end
    end
  end
end
