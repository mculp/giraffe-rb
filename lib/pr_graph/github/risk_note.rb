# frozen_string_literal: true

require "erb"

module PrGraph
  module GitHub
    # The one risk comment and the one pr-risk label on a pull request. Posting again edits the comment and swaps the
    # label, so an interrupted or repeated post leaves one of each.
    class RiskNote
      MARKER = "<!-- giraffe:risk -->"
      PREFIX = "pr-risk:"
      AUTHORED = "query($id:ID!) { node(id:$id) { ... on IssueComment { viewerDidAuthor } } }"

      def self.own?(body) = body.to_s.start_with?(MARKER)

      def initialize(transport)
        @transport = transport
      end

      def post(candidate_sha:, level:, body:, **target)
        pull = PrInput.pull(target)
        confirm_head!(pull, candidate: candidate_sha)
        id = write_comment(pull, text: "#{MARKER}\n#{body}")
        set_label(pull, name: "#{PREFIX}#{level}")
        {"comment_id" => id, "label" => "#{PREFIX}#{level}"}
      end

      private

      attr_reader :transport

      # The model worked since the pull request was last read, and a note about an old head would mislead.
      def confirm_head!(pull, candidate:)
        row = transport.get(pull.endpoint)
        return if row["state"] == "open" && row.dig("head", "sha") == candidate
        raise GitHubPrCi::AdapterError, "pull request changed before posting its risk"
      end

      def write_comment(pull, text:)
        existing = rows(pull.issue_comments).find { |row| self.class.own?(row["body"]) && authored?(row) }
        return send_body("POST", endpoint: pull.issue_comments, text: text) unless existing
        return existing.fetch("id") if existing["body"] == text
        send_body("PATCH", endpoint: "#{pull.repository}/issues/comments/#{existing.fetch('id')}", text: text)
      end

      # Anyone can copy the marker, so GitHub says whether the comment came from this account.
      def authored?(row)
        found = transport.capture_json("gh", "api", "graphql", "-f", "query=#{AUTHORED}", "-f", "id=#{row.fetch('node_id')}")
        found.dig("data", "node", "viewerDidAuthor") == true
      end

      def send_body(verb, endpoint:, text:)
        transport.capture_json("gh", "api", "-X", verb, endpoint, "-f", "body=#{text}").fetch("id")
      end

      def set_label(pull, name:)
        labels = "#{pull.repository}/issues/#{pull.number}/labels"
        current = rows(labels).map { |row| row.fetch("name") }.select { |label| label.start_with?(PREFIX) }
        transport.capture("gh", "api", "-X", "POST", labels, "-f", "labels[]=#{name}") unless current.include?(name)
        (current - [name]).each { |label| transport.capture("gh", "api", "-X", "DELETE", "#{labels}/#{ERB::Util.url_encode(label)}") }
      end

      def rows(endpoint) = transport.pages("#{endpoint}?per_page=100").flatten
    end
  end
end
