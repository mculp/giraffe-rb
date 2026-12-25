# frozen_string_literal: true

require "fileutils"
require_relative "handover"

module Giraffe
  module Eval
    module Lifecycle
      # Puts the scripted model where Giraffe looks for the trial's claude command.
      class Understudy
        SKIP = {"node" => "REPRODUCE", "reason" => "A script writes the first version of the change."}.freeze

        # The workflow of an arm that gets its first version from the script. Claude can take a ticket for a bug report, and
        # then the change owes a test that fails without it. The script's has none, so nothing is reproduced.
        def self.workflow(own)
          left_out = own.values_at("removed", "skips").flatten.compact.map { |entry| entry.is_a?(Hash) ? entry["node"] : entry }
          {"finish" => "DONE"}.merge(left_out.include?(SKIP["node"]) ? {} : {"skips" => [*own["skips"], SKIP]})
        end

        # Only for what gets the first version of the change published.
        def self.open(scenario, stage:)
          own = File.join(stage.tools, "claude")
          FileUtils.mv(File.join(stage.bin, "claude"), own)
          new(scenario, stage: stage).install("Handover", "own: \"#{own}\"")
        end

        def initialize(scenario, stage:)
          @scenario, @stage = scenario, stage
        end

        # For the whole run, or with the class and the arguments of a model that does less.
        def install(model = "StandIn", *more)
          stage.command("claude", ruby: <<~RUBY)
            require "#{File.expand_path('handover', __dir__)}"
            include Giraffe::Eval::Lifecycle
            #{model}.new(#{[*given, *more].join(', ')}).call(ARGV)
          RUBY
        end

        private

        attr_reader :scenario, :stage

        def given = ["Scenario.read(\"#{scenario.path('scenario.json')}\")", "state: Gh::State.new(\"#{stage.github}/state.json\")"]
      end
    end
  end
end
