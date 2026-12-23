# frozen_string_literal: true

module Giraffe
  module Workflows
    # Whether a workflow runs INVESTIGATE's three calls. By default the compiled plan skips the stage, and PLAN
    # researches the repository itself. The stage runs when a workflow asks for it: `enabled: true` or any other option
    # on INVESTIGATE, or a node placed before it. Naming a model for it in the configuration's `models` asks too.
    # The skip is pinned with the plan, so a run whose plan was pinned without it still runs the stage.
    class InlineResearch
      NODE = "INVESTIGATE"
      PRESET = "giraffe-deep-investigate"
      # This exact entry belongs to the engine: it is derived on every compile and never locked by inheritance.
      SKIP = {"node" => NODE, "reason" => "PLAN researches the repository itself"}.freeze

      # The skips an author wrote.
      def self.authored(skips) = skips - [SKIP]

      # `enabled: false` turns the stage off whatever else in the workflow or configuration asks for it.
      def self.declined?(form) = options(form)["enabled"] == false

      def self.options(form) = form.fetch("settings", {}).fetch(NODE, {})

      def self.dropped?(form)
        form.fetch("removed", []).include?(NODE) || authored(form.fetch("skips", [])).any? { |entry| entry["node"] == NODE }
      end

      # The built-in workflow that asks for the stage. It ends where the repository's workflow does. It stays available
      # when that workflow drops the stage, which it then drops too, so workflows saved on top of it still compile.
      def self.preset(base, root:)
        {PRESET => base.merge("id" => PRESET, "name" => "Deep Investigate", "finish" => root["finish"], "settings" => {NODE => {"enabled" => true}})}
      end

      def initialize(config) = @config = config

      def apply(form)
        skips = self.class.authored(form.fetch("skips", [])) + (inline?(form) ? [SKIP] : [])
        skips.empty? ? form.except("skips") : form.merge("skips" => skips)
      end

      # The skips the engine writes, for an editor to recognize and to add to a draft that does not ask for the stage.
      # `requested` says that the configuration asks for it, so only a draft that declines it gets the skip.
      def default_skips = [SKIP.merge("requested" => model_named?)]

      private

      attr_reader :config

      def inline?(form) = !self.class.dropped?(form) && !requested?(form)

      def requested?(form)
        return false if self.class.declined?(form)
        self.class.options(form).any? || form["nodes"].any? { |node| node["before"] == NODE } || model_named?
      end

      def model_named? = config["models"].is_a?(Hash) && !config["models"]["investigate"].to_s.empty?
    end
  end
end
