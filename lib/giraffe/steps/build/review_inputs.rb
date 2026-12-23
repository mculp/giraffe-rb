# frozen_string_literal: true

require_relative "bot_repairs"

module Giraffe
  module Steps
    class Build
      # What BUILD's reviewer reads: the candidate and its checks, the bot findings it has to keep repaired, and what
      # is left for later steps to verify.
      class ReviewInputs
        def initialize(context) = @context = context

        def for(plan, checks:)
          diff = context.git.diff(context.worktree, base: context.base_sha)
          {"plan" => plan, "diff" => diff, "checks" => checks, "verified_after_build" => later_checks}.merge(BotRepairs.for_review(context.runtime))
        end

        private

        attr_reader :context

        def config = context.run.config

        def later_checks
          {"build_sandbox" => config["build_sandbox"], "verify_checks" => config["verify_checks"].to_a,
           "screen_checks" => config["screen_checks"].to_a, "workflow_tools" => tools}.compact
        end

        # Tool nodes only ever run after BUILD.
        def tools
          nodes = config["workflow_snapshot"].to_h.fetch("nodes", [])
          nodes.filter_map { |node| node["tool"] if node["kind"] == "tool" }
        end
      end
    end
  end
end
