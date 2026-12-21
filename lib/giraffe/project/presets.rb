# frozen_string_literal: true

require_relative "../workflows/contract"
require_relative "presets/base"
require_relative "presets/prototype"
require_relative "presets/stack"

module Giraffe
  module Project
    # Project-scoped presets reuse ordinary issue runs and their delivery gates.
    class Presets
      def initialize(project, launcher: nil, outcomes: nil, pr_client: nil)
        @project, @launcher, @outcomes, @pr_client = project, launcher, outcomes, pr_client
      end

      def tick(preview)
        preset = Workflows::Contract.project_mode(project.workflow) == "prototype" ? Prototype : Stack
        preset.new(project, launcher: launcher, outcomes: outcomes, pr_client: pr_client).tick(preview)
      end

      private

      attr_reader :project, :launcher, :outcomes, :pr_client
    end
  end
end
