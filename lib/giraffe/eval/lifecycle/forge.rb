# frozen_string_literal: true

require_relative "examiner"
require_relative "report"
require_relative "reviewer"

module Giraffe
  module Eval
    module Lifecycle
      # What happens on GitHub's side while a trial runs. A thread watches the pull request, runs CI on every commit that is
      # pushed to it and then has the review bot read it, each after a wait, as the real ones do.
      class Forge
        # Seconds from a push to CI's results and to the bot's review. The review comes last, so an arm that stops when CI
        # is green never sees it.
        Pace = Data.define(:ci, :review)
        LIVE = Pace.new(ci: 10, review: 40)
        TICK = 0.2

        attr_reader :error

        def initialize(scenario, stage:, checks:, pace: LIVE)
          @scenario, @stage, @checks, @pace = scenario, stage, checks, pace
          @state, @origin, @closing = stage.state, Gh::Origin.new(stage.origin), false
        end

        # Serves the pull request while the block runs, and returns what the block returned. The last commit then still gets
        # its results and its review, at once, because a person who opens the pull request later sees them.
        def serve
          thread = Thread.new { watch }
          yield
        ensure
          @closing = true
          thread&.join
        end

        private

        attr_reader :scenario, :stage, :checks, :pace, :state, :origin, :closing

        def watch
          step until closing && unseen.nil?
        rescue StandardError => e
          @error = "#{e.class}: #{e.message}"
        end

        def step
          sha = unseen
          sha ? receive(sha, pushed: now) : sleep(TICK)
        end

        def head = origin.head(state.read.dig("pull", "head"))

        # The commit the pull request is at, when CI has not seen it yet.
        def unseen = head.then { |sha| sha unless state.read["commits"].key?(sha) }

        def receive(sha, pushed:)
          state.update { |data| Report.new(data, sha: sha).start(scenario.jobs) }
          Examiner.open(scenario, origin: stage.origin, sha: sha, checks: checks) do |examiner|
            test(examiner, sha: sha, ready: pushed + pace.ci)
            review(examiner, sha: sha, ready: pushed + pace.review)
          end
        end

        def test(examiner, sha:, ready:)
          results = scenario.jobs.to_h { |name| [name, examiner.job(name)] }
          wait(ready, sha: sha)
          state.update { |data| Report.new(data, sha: sha).finish(results) }
        end

        # The bot drops a commit that a newer push has replaced.
        def review(examiner, sha:, ready:)
          findings = examiner.findings
          wait(ready, sha: sha)
          state.update { |data| Reviewer.new(data, origin: origin, sha: sha).post(findings) } if head == sha
        end

        def wait(time, sha:)
          sleep(TICK) until closing || now >= time || head != sha
        end

        def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end
    end
  end
end
