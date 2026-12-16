# frozen_string_literal: true

module Giraffe
  # Every return to BUILD, read from the run's edge events: the loop, its trigger, which attempt it was, how much
  # of the declared budget is left, and the reason the edge already must carry. A retry with no reason is never listed.
  module RetryHistory
    module_function

    def call(events, plan:)
      held, seen = budgets(plan), Hash.new(0)
      returns(events).filter_map do |event|
        entry = budget_for(held, trigger: event["from"], plan: plan)
        row(event, entry: entry, attempt: seen[entry ? entry["trigger"] : event["from"]] += 1)
      end
    end

    def budget_for(held, trigger:, plan:)
      return held[trigger] if held.key?(trigger)
      before = Array(plan.is_a?(Hash) ? plan["nodes"] : nil).find { |n| n.is_a?(Hash) && n["id"] == trigger }&.fetch("before", nil)
      held[before] if before
    end

    def budgets(plan)
      loops = plan.is_a?(Hash) ? plan["loops"] : nil
      Array(loops).select { |entry| entry.is_a?(Hash) }.to_h { |entry| [entry["trigger"], entry] }
    end

    def returns(events)
      Array(events).select { |event| event["e"] == "edge" && event["to"] == "BUILD" }
    end

    def row(event, entry:, attempt:)
      reason = event["reason"].to_s.strip
      return if reason.empty?
      trigger = event["from"]
      {"loop" => entry ? "#{trigger} -> BUILD" : "#{trigger} repair", "trigger" => trigger, "attempt" => attempt,
       "remaining" => remaining(entry, attempt: attempt), "reason" => reason, "seq" => event["seq"]}
    end

    def remaining(entry, attempt:)
      [entry["retries"] - attempt, 0].max if entry && entry["retries"].is_a?(Integer)
    end
  end
end
