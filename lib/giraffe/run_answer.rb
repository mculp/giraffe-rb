# frozen_string_literal: true

require_relative "investigation_scope"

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

    def answer(question_id, text, expected_revision: nil, &after) = within_lock(expected_revision, after) { call(question_id, text) }
    def answer_batch(pairs, expected_revision: nil, &after) = within_lock(expected_revision, after) { call_batch(pairs) }

    def call(question_id, text)
      apply([question_id], RunState.answer(@run.state, question_id, text, stops: active_stops))
    end

    def call_batch(pairs)
      apply(pairs.map(&:first), RunState.answer_batch(@run.state, pairs, stops: active_stops))
    end

    private

    def within_lock(expected_revision, after)
      @run.lock(expected_revision: expected_revision) do
        @run.check_cancelled!
        yield
        after&.call
      end
    end

    def apply(question_ids, changes)
      changes = InvestigationScope.new(@run).attach(changes, question_ids)
      validate_storable!(changes)
      question_ids.each { |id| @run.coordinator.record_human_answer(question_id: id) } if File.exist?(@run.path)
      @run.update(**changes)
    end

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
