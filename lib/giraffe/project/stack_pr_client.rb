# frozen_string_literal: true

require_relative "../../pr_graph/logs/errors"
require_relative "../../pr_graph/github/command_runner"
require_relative "../../pr_graph/github/transport"

module Giraffe
  module Project
    # Reads and retargets stacked pull requests through the retrying GitHub transport.
    class StackPrClient
      FIELDS = "state,baseRefName,headRefOid"

      def initialize(transport = nil)
        @transport = transport || PrGraph::GitHub::Transport.new(PrGraph::CommandRunner.new)
      end

      def view(repo, number)
        transport.capture_json("gh", "pr", "view", number.to_s, "--repo", repo, "--json", FIELDS)
      end

      def edit_base(repo, number, base:)
        transport.capture("gh", "pr", "edit", number.to_s, "--repo", repo, "--base", base)
      end

      private

      attr_reader :transport
    end
  end
end
