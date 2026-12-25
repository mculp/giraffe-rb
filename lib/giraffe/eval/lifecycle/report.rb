# frozen_string_literal: true

require_relative "gh/cli"

module Giraffe
  module Eval
    module Lifecycle
      # Writes CI's jobs for one commit into the simulated GitHub.
      class Report
        def initialize(state, sha:)
          @state, @sha = state, sha
        end

        def start(names)
          run = 5_000 + state["commits"].size + 1
          jobs = names.each_with_index.map { |name, index| {"id" => (run * 10) + index + 1, "name" => name, "status" => "in_progress", "conclusion" => nil, "started_at" => Gh::State.now, "completed_at" => nil, "log" => ""} }
          state["commits"][sha] = {"run" => run, "pushed_at" => Gh::State.now, "jobs" => jobs}
        end

        def finish(results)
          state.dig("commits", sha, "jobs").each do |job|
            result = results.fetch(job["name"])
            job.merge!("status" => "completed", "conclusion" => result.passed ? "success" : "failure", "completed_at" => Gh::State.now, "log" => result.log)
          end
        end

        private

        attr_reader :state, :sha
      end
    end
  end
end
