# frozen_string_literal: true

require "fileutils"
require_relative "handover"

module Giraffe
  module Eval
    module Lifecycle
      # Puts the scripted model where Giraffe looks for the trial's claude command.
      class Understudy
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
