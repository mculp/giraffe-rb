# frozen_string_literal: true

require_relative "../workflows/contract"
require_relative "presets/base"
require_relative "presets/prototype"
require_relative "presets/stack"

module Giraffe
  module Project
    # Project-scoped presets reuse ordinary issue runs and their delivery gates.
    class Presets
      def initialize(project, launcher: nil, outcomes: nil)
        @project, @launcher, @outcomes = project, launcher, outcomes
      end

      def tick(preview)
        preset = Workflows::Contract.project_mode(@project.workflow&.dig("id")) == "prototype" ? Prototype : Stack
        preset.new(@project, @launcher, @outcomes).tick(preview)
      end
    end
  end
end
