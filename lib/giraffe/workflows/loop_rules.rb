# frozen_string_literal: true

require_relative "contract"

module Giraffe
  module Workflows
    # A repair loop returns a later stage to BUILD. The retry budget is any positive integer; the author picks the
    # ceiling. A cycle is only legal when declared here, and its trigger must still reach completion.
    class LoopRules
      def initialize(form, graph)
        @form, @graph = form, graph
      end

      def check!
        loops = @form.fetch("loops", [])
        raise Invalid, "Use up to #{Contract::MAX_LOOPS} loops." unless loops.is_a?(Array) && loops.size <= Contract::MAX_LOOPS
        loops.each { |entry| loop!(entry) }
        triggers = loops.map { |entry| entry["trigger"] }
        raise Invalid, "Declare at most one loop per trigger stage." unless triggers.uniq == triggers
      end

      private

      def loop!(entry)
        Contract.fields!(entry, %w[trigger target exit retries])
        trigger!(entry)
        budget!(entry, entry["trigger"])
        reaches!(entry["trigger"])
      end

      BLOCKING_KINDS = %w[tool check review].freeze

      def trigger!(entry)
        trigger = entry["trigger"]
        raise Invalid, "A loop needs a trigger stage." unless trigger.is_a?(String) && valid_trigger?(trigger)
        refuse!(trigger, "loop must return to BUILD.") unless entry["target"] == "BUILD"
        refuse!(trigger, "cannot trigger a loop.") if %w[BUILD DONE].include?(trigger)
        refuse!(trigger, "loop was removed from this workflow.") unless @graph.steps.include?(trigger)
      end

      def valid_trigger?(trigger)
        Contract::STAGES.include?(trigger) ||
          Array(@form["nodes"]).any? { |n| n.is_a?(Hash) && n["id"] == trigger && BLOCKING_KINDS.include?(n["kind"]) }
      end

      def budget!(entry, trigger)
        retries = entry["retries"]
        refuse!(trigger, "loop needs a retry budget that is a whole number above zero.") unless retries.is_a?(Integer) && retries.positive?
        refuse!(trigger, "loop needs an exit condition: #{Contract::LOOP_EXITS.join(', ')}.") unless Contract::LOOP_EXITS.include?(entry["exit"])
      end

      # Conditional gates are scheduled with the finish, so a loop on one of them still reaches completion.
      def reaches!(trigger)
        refuse!(trigger, "runs before BUILD, so it cannot return to BUILD.") unless @graph.ancestors(trigger).include?("BUILD")
        finish = @form["finish"]
        return if trigger == finish || @graph.ancestors(finish).include?(trigger) || Contract.gates(finish).include?(trigger)
        refuse!(trigger, "loop has no path to completion once its budget is spent.")
      end

      def refuse!(trigger, message)
        raise Invalid.new("#{trigger} #{message}", location: Invalid.stage(trigger))
      end
    end
  end
end
