# frozen_string_literal: true

module Giraffe
  # Records a person's answer in run state, resets failure recurrence (and lifts active recurrence stops),
  # and formats the question opened when a coordinator recurrence stop pauses a run.
  class RunAnswer
    def self.stop_fields(run, error)
      message = PrGraph::ContentScan.redact(error.message)
      return {error: message} unless recurrence_stop?(error, message)

      stop = run.coordinator.snapshot.dig("failure_queue", "active_stops").to_a.last
      return {error: message} unless stop

      {error: message, questions: [stop_question(stop, message)]}
    end

    def self.recurrence_stop?(error, message)
      error.is_a?(PrGraph::Coordinator::CoordinatorError) && message.start_with?("run stopped by recurring failure(s):")
    end

    def self.stop_question(stop, message)
      {"id" => stop.fetch("stop_id"), "text" => "#{message}. Answer with guidance to lift the stop and resume.",
       "role" => "verify", "kind" => "recurrence_stop"}
    end

    def initialize(run)
      @run = run
    end

    def call(question_id, text)
      changes = RunState.answer(@run.state, question_id, text, stops: active_stops)
      validate_storable!(changes)
      @run.coordinator.record_human_answer(question_id: question_id) if File.exist?(@run.path)
      @run.update(**changes)
    end

    private

    def active_stops
      return [] unless File.exist?(@run.path)

      @run.coordinator.snapshot.dig("failure_queue", "active_stops").to_a
    end

    def validate_storable!(changes)
      proposed = @run.state.merge(changes.transform_keys(&:to_s)).merge("revision" => @run.state.fetch("revision") + 1)
      reason = PrGraph::ContentScan.violation(proposed, JSON.generate(proposed))
      raise UnstorableContent, "state was not stored: #{reason}" if reason
    end
  end
end
