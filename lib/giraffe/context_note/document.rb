# frozen_string_literal: true

require_relative "../../pr_graph/content/content_scan"

module Giraffe
  class ContextNote < Steps::PostPublication
    # The note as a store receives it. Its key names the pull request, so every store can find the one it already holds.
    class Document
      def initialize(output, ticket:, publication:)
        @output, @ticket, @publication = output, ticket, publication
      end

      def title = clean("#{ticket['id']}: #{output.fetch('title')}")
      def note = ContextWriters::Note.new(key: "#{repository}##{pull_request.fetch('number')}", title: title, body: body, metadata: metadata)

      private

      attr_reader :output, :ticket, :publication

      def repository = publication.dig("repository", "name_with_owner")
      def pull_request = publication.fetch("pull_request")

      def metadata
        {"ticket" => ticket["id"], "ticket_url" => ticket["url"], "repository" => repository, "pr" => pull_request["number"], "pr_url" => pull_request["url"]}.compact
      end

      def body
        sections = [output.fetch("summary"), section("Decisions", lines: decisions), section("Left out or assumed", lines: output.fetch("follow_ups")),
                    section("Source", lines: metadata.values_at("ticket_url", "pr_url").compact)]
        clean("#{sections.compact.join("\n\n")}\n")
      end

      def decisions = output.fetch("decisions").map { |item| "#{item['decision']} #{item['reason']} (`#{item['ref'].delete('`')}`)" }
      def section(heading, lines:) = lines.empty? ? nil : "## #{heading}\n\n#{lines.map { |line| "- #{line}" }.join("\n")}"
      def clean(text) = PrGraph::ContentScan.redact(text)
    end
    private_constant :Document
  end
end
