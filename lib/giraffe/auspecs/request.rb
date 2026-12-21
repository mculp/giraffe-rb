# frozen_string_literal: true

module Giraffe
  module Auspecs
    # What to plan for. `planner` is its argument array, and an empty one means look for it on PATH.
    Request = Data.define(:root, :config, :base, :candidate, :planner, :timeout) do
      def self.build(config:, **options)
        defaults = {root: Dir.pwd, base: "origin/main", candidate: "HEAD", planner: [], timeout: 60}
        new(config: config, **defaults, **options)
      end
    end
  end
end
