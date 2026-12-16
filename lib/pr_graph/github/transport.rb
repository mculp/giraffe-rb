# frozen_string_literal: true

require "json"

module PrGraph
  module GitHub
    class Transport
      ACCEPT = "Accept: application/vnd.github+json"

      def initialize(runner) = @runner = runner

      def get(endpoint) = capture_json("gh", "api", "-H", ACCEPT, endpoint)

      def pages(endpoint)
        capture_json("gh", "api", "--paginate", "--slurp", "-H", ACCEPT, endpoint)
      end

      def capture(*command) = runner.capture(*command)
      def capture_json(*command) = JSON.parse(capture(*command))

      private

      attr_reader :runner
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
