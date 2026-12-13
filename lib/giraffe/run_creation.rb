# frozen_string_literal: true

module Giraffe
  # Persist enough to reopen the run before acknowledging its creation. For a
  # queued run the first mirror sync belongs to the independent writer.
  class RunCreation
    def initialize(config, ticket, id, deferred)
      raise Error, "invalid run ID" unless id.match?(PrGraph::EventLog::UUID)
      @config, @ticket, @id, @deferred = config, ticket, id, deferred
      @path = File.join(config["runs_dir"], id, "run.jsonl")
    end

    def create
      FileUtils.mkdir_p(@config["runs_dir"], mode: 0o700)
      Dir.mkdir(File.dirname(@path), 0o700)
      run = yield(@path, state)
      run.save!
      emit_start(run)
    end

    private

    def state
      {"version" => 1, "run_id" => @id, "session" => "giraffe-#{@id}", "revision" => 0,
       "config" => @config.data, "ticket" => @ticket, "status" => @deferred ? "queued" : "running",
       "questions" => [], "answers" => {}, "runtime" => {}, "created_at" => Time.now.utc.iso8601(6), "error" => nil}
    end

    def emit_start(run)
      payload = {"e" => "run_start", "entry" => "ticket", "ticket" => @ticket.fetch("id")}
      run.store.event_log.emit(@path, run_id: @id, session: run.state["session"], payload: payload)
      run
    end
  end
end
