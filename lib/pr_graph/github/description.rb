# frozen_string_literal: true

module PrGraph
  module GitHub
    class Description
      def initialize(transport)
        @transport = transport
      end

      # Read just before updating the summary, in case the PR changed while the model worked.
      def read(candidate_sha:, **target)
        row = transport.get(PrInput.pull(target).endpoint)
        unless row["state"] == "open" && row.dig("head", "sha") == candidate_sha
          raise GitHubPrCi::AdapterError, "pull request changed before editing its description"
        end
        row["body"].to_s
      end

      def edit(body_file:, **target)
        pull = PrInput.pull(target)
        PrInput.body!(body_file)
        transport.capture("gh", "pr", "edit", pull.number.to_s, "--repo", pull.repo, "--body-file", File.expand_path(body_file))
        {"pr_number" => pull.number, "edited" => true}
      end

      private

      attr_reader :transport
    end
  end
end
