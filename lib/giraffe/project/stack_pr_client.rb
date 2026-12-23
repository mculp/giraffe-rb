# frozen_string_literal: true

require_relative "../../pr_graph/logs/errors"
require_relative "../../pr_graph/github/command_runner"
require_relative "../../pr_graph/github/transport"

module Giraffe
  module Project
    # Reads and retargets stacked pull requests through the retrying GitHub transport.
    class StackPrClient
      FIELDS = "state,baseRefName,headRefOid,headRefName,isCrossRepository"

      def initialize(transport = nil)
        @transport = transport || PrGraph::GitHub::Transport.new(PrGraph::CommandRunner.new)
      end

      # Called as view(repo, number); splatted so callers keep the natural positional order.
      def view(*pr)
        repo, number = pr
        transport.capture_json("gh", "pr", "view", number.to_s, "--repo", repo, "--json", FIELDS)
      end

      # Called as edit_base(repo, number, base:).
      def edit_base(*pr, base:)
        repo, number = pr
        transport.capture("gh", "pr", "edit", number.to_s, "--repo", repo, "--base", base)
      end

      private

      attr_reader :transport
    end
  end
end
