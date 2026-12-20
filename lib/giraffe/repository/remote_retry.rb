# frozen_string_literal: true

require "forwardable"
require_relative "../../pr_graph/transient_retry"

module Giraffe
  class Repository
    # Wraps a command so only git fetch and push, which use the network, are retried when they fail transiently.
    class RemoteRetry
      extend Forwardable

      REMOTE = %w[fetch push].freeze

      def_delegators :command, :capture

      def initialize(command:, sleeper:)
        @command = command
        @policy = PrGraph::TransientRetry.new(sleeper: sleeper, matcher: PrGraph::TransientRetry::GIT_PATTERNS)
      end

      def run!(argv, **options)
        return command.run!(argv, **options) unless remote?(argv.drop(1))
        retrying(argv, **options)
      end

      private

      attr_reader :command, :policy

      # Only Giraffe::Error is retried; anything else is thrown past the policy and re-raised as is.
      def retrying(argv, **options)
        other = catch(:other) { return policy.run { attempt(argv, **options) } }
        raise other
      end

      def attempt(argv, **options)
        command.run!(argv, **options)
      rescue Giraffe::Error
        raise
      rescue StandardError => error
        throw :other, error
      end

      def remote?(args)
        rest = args.dup
        rest.shift(2) while %w[-c -C].include?(rest.first)
        REMOTE.include?(rest.first)
      end
    end
  end
end
