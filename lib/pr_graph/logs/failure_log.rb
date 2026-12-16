# frozen_string_literal: true

require_relative "failure_write"

module PrGraph
  class FailureLog
    class FailureError < ContractError; end

    ID = /\A[A-Za-z0-9][A-Za-z0-9._:\/-]{0,127}\z/.freeze
    REVISION = /\A[^\r\n]{1,128}\z/.freeze
    DEFAULT_CONTRACT = File.expand_path("../../../references/failure-contract-v1.json", __dir__)
    FORMAT = Logs::JournalFormat.new(empty: "failure log is empty", torn: "torn final failure event; log was not modified",
                                     legacy: "unsupported legacy failure event at line %s",
                                     malformed: "malformed failure JSON at line %s: %s; log was not modified", error: FailureError)
    Write = Data.define(:execution_path, :run_id, :session, :finding, :stop_history)
    History = Data.define(:paths, :events, :execution)

    attr_reader :contract

    def initialize(contract_path: nil, execution_log: EventLog.new)
      @contract = Logs::ContractFile.new(contract_path || DEFAULT_CONTRACT, "failure", FailureError).read
      @execution_log = execution_log
      @rules = Logs::FailureRules.new(contract, execution_log: execution_log)
      rules.validate_contract!
    end

    def version = rules.version
    def max_consecutive_cycles = rules.cap
    def read(path, allow_empty: false) = journal(path).read(allow_empty: allow_empty)

    def validate_file!(path, execution_events:)
      validate_sequence!(read(path, allow_empty: true), execution_events: execution_events)
    end

    def validate_sequence!(events, execution_events:)
      execution = Logs::FailureExecution.new(execution_events, nodes: execution_log.contract.dig("graph", "nodes"))
      Logs::FailureReplay.new(rules, execution: execution).replay(events)
    end

    def record_resume(path, execution_path:, resume:)
      rules.validate_resume!(resume)
      paths = Logs::JournalPaths.new(path, execution_path)
      identity = Logs::RunIdentity.new(resume.fetch("run_id"), resume.fetch("session"))
      journal(path).locked { append_resume(paths, identity: identity, resume: resume) }
    end

    # Preserve the separate destination and finding keywords at the external boundary.
    def record(path, finding:, stop_history: nil, **destination)
      request = Write.new(**destination, finding: finding, stop_history: stop_history)
      rules.validate_finding!(finding)
      paths = Logs::JournalPaths.new(path, request.execution_path)
      identity = Logs::RunIdentity.new(request.run_id, request.session)
      journal(path).locked { append_finding(paths, identity: identity, request: request) }
    end

    def validate_identity!(*identity) = rules.validate_identity!(Logs::FailureIdentity.new(*identity))

    def build_batch(pending:, candidate_sha:, batch_id: SecureRandom.uuid)
      batches.build(pending: pending, candidate_sha: candidate_sha, batch_id: batch_id)
    end

    def consecutive_batches(processed_batches:, failure_id:, cleared_batch_ids: [])
      batches.consecutive(processed_batches: processed_batches, failure_id: failure_id, cleared_batch_ids: cleared_batch_ids)
    end

    def stop_history(processed_batches:, failure_id:, cleared_batch_ids: [])
      history = consecutive_batches(processed_batches: processed_batches, failure_id: failure_id, cleared_batch_ids: cleared_batch_ids)
      {"batch_ids" => history.map { |batch| batch.fetch("batch_id") }} if history.length >= max_consecutive_cycles
    end

    private

    attr_reader :execution_log, :rules

    def batches = Logs::FailureBatches.new(rules)
    def journal(path) = Logs::JournalFile.new(path, format: FORMAT, directory_mode: 0o700)

    def read_history(paths)
      events = read(paths.path, allow_empty: true)
      execution = execution_log.validate_file!(paths.execution_path)
      History.new(paths, events, execution)
    end

    def writer(history, identity:, projection: {})
      Logs::FailureWrite.new(history.events, envelope: Logs::EventEnvelope.new(version, identity),
                             projection: projection, cap: max_consecutive_cycles)
    end

    def finding_writer(history, identity:)
      projection = validate_sequence!(history.events, execution_events: history.execution)
      writer(history, identity: identity, projection: projection)
    end

    def append_finding(paths, identity:, request:)
      history = read_history(paths)
      additions, result = finding_writer(history, identity: identity).finding(request.finding, stop_history: request.stop_history)
      append_checked(additions, history: history) unless additions.empty?
      result
    end

    def append_resume(paths, identity:, resume:)
      history = read_history(paths)
      additions = writer(history, identity: identity).resume(resume)
      append_checked(additions, history: history)
      additions.first
    end

    def append_checked(additions, history:)
      validate_sequence!(history.events + additions, execution_events: history.execution)
      append_events!(history.paths.path, additions)
    end

    # StoredFailureLog mirrors the validated append here.
    def append_events!(*batch)
      write = Logs::JournalAppend.new(*batch)
      journal(write.path).append(write.rows)
    end
  end
end
