# frozen_string_literal: true

require "json"
require_relative "../transient_retry"
require_relative "retryable_command"

module PrGraph
  module GitHub
    class Transport
      ACCEPT = "Accept: application/vnd.github+json"

      def initialize(runner, sleeper: Kernel.method(:sleep), retry_policy: nil)
        @runner = runner
        @retry_policy = retry_policy || TransientRetry.new(sleeper: sleeper)
      end

      def get(endpoint) = capture_json("gh", "api", "-H", ACCEPT, endpoint)

      def pages(endpoint)
        capture_json("gh", "api", "--paginate", "--slurp", "-H", ACCEPT, endpoint)
      end

      def capture(*command)
        return runner.capture(*command) unless RetryableCommand.new(command).retryable?

        retry_policy.run { runner.capture(*command) }
      end

      def capture_json(*command) = JSON.parse(capture(*command))

      private

      attr_reader :runner, :retry_policy
    end

    Pull = Data.define(:repo, :number) do
      def repository = "repos/#{repo}"
      def endpoint = "#{repository}/pulls/#{number}"
      def issue_comments = "#{repository}/issues/#{number}/comments"
      def review_comments = "#{endpoint}/comments"
      def reviews = "#{endpoint}/reviews"
    end
  end
end
