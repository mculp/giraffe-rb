# frozen_string_literal: true

require "fileutils"
require_relative "gh/cli"

module Giraffe
  module Eval
    module Lifecycle
      # The pull request that plain Claude takes over: the first version of the change, with the mistakes that its ticket
      # expects. Its branch is left checked out.
      class FirstVersion
        def self.open(scenario, stage:) = new(scenario, stage: stage).open

        def initialize(scenario, stage:)
          @scenario, @stage, @files = scenario, stage, scenario.steps.first
        end

        def open
          push
          fields = {"head" => branch, "base" => "main", "draft" => true, **scenario.pull_request(files)}
          stage.state.update { |state| Gh::Pull.new(state, origin: Gh::Origin.new(stage.origin)).create(fields) }
        end

        private

        attr_reader :scenario, :stage, :files

        def branch = scenario.ticket.fetch("id").downcase

        def push
          stage.git("checkout", "-q", "-b", branch)
          FileUtils.cp_r("#{files}/.", stage.repo)
          stage.git("add", "-A")
          stage.git("commit", "-q", "-m", scenario.pull_request(files).fetch("title"))
          stage.git("push", "-q", "-u", "origin", branch)
        end
      end
    end
  end
end
