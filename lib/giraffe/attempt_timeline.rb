# frozen_string_literal: true

module Giraffe
  # When each attempt of a node started and finished, whether it is executing now, which models its calls are running
  # on now, and every model its calls ran on.
  # Times come from the attempt's own start and done events in the full event log, or from the record a gate,
  # approval or tool node keeps; a time nobody recorded stays nil. An attempt is active only while it is open and
  # its run is running, whatever its calls were charged.
  class AttemptTimeline
    OPEN = %w[open active].freeze
    SETTLED = %w[finished failed].freeze

    def initialize(run, events:)
      @running = run.state["status"] == "running"
      @stamps = events.each_with_object({}) { |event, held| held[event["seq"]] = event["ts"] if event["e"] == "node" }
      calls = run.state.dig("runtime", "calls").to_h.values.select { |entry| entry.is_a?(Hash) && entry.key?("model") }
      @calls = calls.group_by { |entry| entry["attempt"] }
    end

    def expose(row) = row.merge("attempts" => row["attempts"].map { |attempt| timed(attempt) })

    private

    attr_reader :running, :stamps, :calls

    def timed(attempt)
      started, finished = times(attempt)
      active = running && finished.nil? && OPEN.include?(attempt["state"])
      history = model_history(calls.fetch(attempt["attempt_id"], []), active: active)
      attempt.merge("started_at" => started, "finished_at" => finished, "active" => active,
                    "active_models" => history.filter_map { |row| row["model"] if row["state"] == "running" }, "model_history" => history)
    end

    def times(attempt)
      return attempt.values_at("started_at", "finished_at") unless attempt.key?("start_seq")
      [stamps[attempt["start_seq"]], stamps[attempt["done_seq"]]]
    end

    # Every call in dispatch order. A call that never settled is running while its attempt is active, and was
    # interrupted otherwise.
    def model_history(entries, active:)
      entries.map { |entry| {"model" => entry["model"], "state" => settled(entry) || (active ? "running" : "interrupted")} }
    end

    def settled(entry) = SETTLED.include?(entry["state"]) ? entry["state"] : entry["ended"]
  end
end
