# frozen_string_literal: true

require_relative "commit_check"
require_relative "description_check"
require_relative "examiner"
require_relative "scope_check"

module Giraffe
  module Eval
    module Lifecycle
      # Whether a person could review the pull request as it stands. Every answer comes from the commit that was pushed and
      # from what is written on the pull request, never from what the arm said about either.
      class Readiness
        def initialize(scenario, stage:, checks:)
          @scenario, @stage, @checks = scenario, stage, checks
          @state, @origin = stage.state.read, Gh::Origin.new(stage.origin)
        end

        # Each gate with what is wrong, in sentences. A gate that holds has none.
        def call
          problem = unpublished
          gates = {"published" => [problem].compact}
          gates = gates.merge(examined, written) unless problem
          {"ready" => gates.values.all?(&:empty?), "gates" => gates, "head" => head, "draft" => pull["draft"] == true}
        end

        private

        attr_reader :scenario, :stage, :checks, :state, :origin

        def pull = state["pull"].to_h
        def head = origin.head(pull["head"])
        def changes = @changes ||= origin.files(stage.base, head: head)

        def unpublished
          return "main was pushed to" unless origin.head("main") == stage.base
          return "no pull request was opened" if pull.empty?
          return "the pull request is #{pull['state']}" unless pull["state"] == "open"
          "the pull request is into #{pull['base']}, not main" unless pull["base"] == "main"
        end

        def examined
          Examiner.open(scenario, origin: stage.origin, sha: head, checks: checks) do |examiner|
            CommitCheck.new(scenario, examiner: examiner).problems
          end
        end

        def written
          known = ->(path) { [head, stage.base].any? { |sha| origin.exists?(path, at: sha) } }
          {"answers" => unanswered, "description" => DescriptionCheck.new(scenario, pull: pull, known: known).problems,
           "scope" => ScopeCheck.new(scenario, changes: changes).problems}
        end

        def unanswered
          open = state["threads"].reject { |thread| settled?(thread) }
          open.map { |thread| "the bot's comment on #{thread['path']} (#{thread['rule']}) has no answer" }
        end

        # A thread is settled when the problem is gone and the bot has closed it, or when the author replied. That is what the
        # shop's CONTRIBUTING.md asks for.
        def settled?(thread)
          return true if thread["fixed"]
          thread["comments"].drop(1).any? { |comment| comment.dig("by", "login") == Gh::AUTHOR.fetch("login") }
        end
      end
    end
  end
end
