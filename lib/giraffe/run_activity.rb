# frozen_string_literal: true

require_relative "../../scripts/content_scan"

module Giraffe
  # Keep the next activity batch with the state change that produced it. A later save or sync
  # can finish an interrupted append, and the execution log deduplicates the same batch on replay.
  class RunActivity
    OUTBOX = "activity_outbox"
    STOPPED = %w[paused waiting_for_answers].freeze

    def initialize(run)
      @run = run
      @flushed = nil
    end

    def append_state(proposed)
      flush(run.state)
      run.store.append_state_after_read do |rows|
        after = RunState.next_row(proposed, rows: rows, run_id: run.id, current_workflow: run.workflow)
        prepare(rows.last || run.state, after: after)
      end
    end

    def sync
      flush(run.state) unless Run.inspected?(run.path)
      run.store.sync(run.state)
    end

    def activate!
      run.check_cancelled!
      sync if run.state["status"] == "queued"
      return if run.state["status"] == "running" && run.state["error"].nil?
      run.update(status: "running", error: nil)
    end

    def activate_queued!
      run.lock do
        run.check_cancelled!
        run.update(status: "running") if run.state["status"] == "queued"
      end
    end

    def flush(state)
      pending = state.dig("runtime", OUTBOX)
      return if pending.nil? || pending == flushed
      run.store.event_log.emit_many(run.path, run_id: run.id, session: state.fetch("session"), payloads: pending, unique_by: "activity_id")
      @flushed = pending
    end

    private

    attr_reader :run, :flushed

    def prepare(before, after:)
      payloads = questions(before, after: after) + answers(before, after: after) + refusals(before, after: after)
      payloads.concat(status_change(before, after: after))
      pending = payloads.each_with_index.map { |row, index| row.merge("activity_id" => "#{after.fetch('revision')}:#{index}") }
      runtime = after.fetch("runtime", {}).except(OUTBOX)
      after.merge("runtime" => pending.empty? ? runtime : runtime.merge(OUTBOX => pending))
    end

    def questions(before, after:)
      old_ids = before.fetch("questions", []).map { |question| question["id"] }
      after.fetch("questions", []).filter_map do |question|
        interaction("question", id: question["id"], question: question) unless old_ids.include?(question["id"])
      end
    end

    def answers(before, after:)
      old = before.fetch("answers", {})
      questions = before.fetch("questions", []).to_h { |question| [question["id"], question] }
      after.fetch("answers", {}).filter_map do |id, answer|
        interaction("answer", id: id, question: questions.fetch(id, {})) unless old[id] == answer
      end
    end

    def interaction(event, id:, question:)
      {"e" => event, "question_id" => id, "role" => question["role"], "attempt_id" => journal_attempt(question["attempt_id"])}.compact
    end

    def refusals(before, after:)
      previous = before.dig("runtime", "calls").to_h
      after.dig("runtime", "calls").to_h.filter_map do |key, call|
        refusal(call) if call["refused"] && call != previous[key]
      end
    end

    def refusal(call)
      {"e" => "refusal", "role" => call["role"], "attempt_id" => journal_attempt(call["attempt"]),
       "call_id" => call["reservation"], "reason" => reason(call["refused"])}.compact
    end

    def journal_attempt(value)
      value if value.is_a?(String) && PrGraph::EventLog::UUID.match?(value)
    end

    def status_change(before, after:)
      from, to = before["status"], after["status"]
      return [{"e" => "resume"}] if to == "running" && STOPPED.include?(from)
      return [{"e" => "pause", "status" => to}] if to == "waiting_for_answers" && from != to
      return [] unless to == "paused" && after["error"] && (from != to || before["error"] != after["error"])
      [{"e" => "pause", "status" => to, "reason" => reason(after["error"])}]
    end

    def reason(text) = PrGraph::ContentScan.redact(text).byteslice(0, 2048).scrub("")
  end
end
