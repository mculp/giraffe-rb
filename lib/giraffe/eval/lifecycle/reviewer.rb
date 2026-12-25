# frozen_string_literal: true

require_relative "gh/cli"

module Giraffe
  module Eval
    module Lifecycle
      # The review bot. It opens a thread for each new finding, resolves its own thread once the problem is gone, and
      # leaves a thread open when someone only disagrees with it. It says something about every commit it reads.
      class Reviewer
        def initialize(state, origin:, sha:)
          @state, @origin, @sha = state, origin, sha
          @pull = Gh::Pull.new(state, origin: origin)
        end

        def post(findings)
          rules = findings.map { |finding| finding.fetch("rule") }
          state["threads"].each { |thread| revisit(thread, broken: rules.include?(thread["rule"])) }
          fresh = findings.reject { |finding| open?(finding.fetch("rule")) }
          fresh.each { |finding| pull.thread(finding, sha: sha) }
          pull.review(summary(fresh.size), by: Gh::BOT, sha: sha)
        end

        private

        attr_reader :state, :origin, :sha, :pull

        def revisit(thread, broken:)
          thread["outdated"] = true unless origin.lines(thread["path"], at: sha).include?(thread["text"])
          thread.merge!("resolved" => true, "fixed" => true) unless broken
        end

        # A finding that was fixed and came back is new. One that a person closed is not.
        def open?(rule) = state["threads"].any? { |thread| thread["rule"] == rule && !thread["fixed"] }

        def summary(count)
          return "**review-bot** found no new issues in #{sha[0, 7]}." if count.zero?
          "**review-bot** found #{count} new potential #{count == 1 ? 'issue' : 'issues'} in #{sha[0, 7]}."
        end
      end
    end
  end
end
