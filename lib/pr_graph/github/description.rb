# frozen_string_literal: true

module PrGraph
  module GitHub
    class Description
      # A pull request's title and body as they are on GitHub.
      Live = Data.define(:title, :body)

      def initialize(transport)
        @transport = transport
      end

      # Read just before updating the summary, in case the PR changed while the model worked.
      def read(candidate_sha:, **target)
        row = transport.get(PrInput.pull(target).endpoint)
        unless row["state"] == "open" && row.dig("head", "sha") == candidate_sha
          raise GitHubPrCi::AdapterError, "pull request changed before editing its description"
        end
        Live.new(title: row["title"].to_s, body: row["body"].to_s)
      end

      # Sends only the part it is given, so that GitHub keeps the other as it is.
      def edit(title: nil, body_file: nil, **target)
        pull = PrInput.pull(target)
        transport.capture("gh", "pr", "edit", pull.number.to_s, "--repo", pull.repo, *title_option(title), *body_option(body_file))
        {"pr_number" => pull.number, "edited" => true}
      end

      private

      attr_reader :transport

      def title_option(title)
        return [] unless title
        PrInput.identity!(title, label: "pull request title")
        ["--title", title]
      end

      def body_option(file)
        return [] unless file
        PrInput.body!(file)
        ["--body-file", File.expand_path(file)]
      end
    end
  end
end
