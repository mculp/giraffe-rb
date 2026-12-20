# frozen_string_literal: true

require_relative "../../errors"
require_relative "../../../../scripts/pr_ci_contract"

module Giraffe
  module Steps
    class Publish
      # A publish that stopped after GitHub had the pull request must not make another. The one it recorded is read back
      # from GitHub, and it has to be what was published: still open, still a draft, and still on the candidate that
      # was verified. Anything else is an error, which pauses the run.
      class Recovery
        def initialize(github:, repo:, expected_draft: true)
          @github, @repo, @expected_draft = github, repo, expected_draft
        end

        # The number of the recorded pull request, once GitHub agrees that it is unchanged.
        def confirm!(saved, candidate:)
          number = saved.fetch("pull_request").fetch("number")
          live = github.reconcile_pr(repo: repo, pr_number: number)
          raise Error, "published PR changed during recovery" unless unchanged?(live, saved: saved, candidate: candidate)
          number
        end

        private

        attr_reader :github, :repo, :expected_draft

        def unchanged?(live, saved:, candidate:)
          pr = live.fetch("pull_request")
          pr["head_sha"] == candidate && pr["is_draft"] == expected_draft && pr["state"] == "open" &&
            PrGraph::PrCiContract.identity_errors(saved, live: live).empty?
        end
      end
    end
  end
end
