# frozen_string_literal: true

require_relative "artifact_blob"
require_relative "artifact_sequence"

module PrGraph
  class ArtifactLog
    SHA256 = Logs::ArtifactRules::SHA256
    OUTCOME_ID = Logs::ArtifactRules::OUTCOME_ID
    DEFAULT_CONTRACT = File.expand_path("../../../references/artifact-contract-v1.json", __dir__)
    FORMAT = Logs::JournalFormat.new(empty: "artifact log is empty", torn: "torn final artifact event; log was not modified",
                                     legacy: "unsupported legacy artifact event at line %s; preserve it read-only",
                                     malformed: "malformed artifact JSON at line %s: %s; log was not modified", error: ContractError)
    Payload = Data.define(:execution_path, :run_id, :session, :metadata, :content)
    Batch = Data.define(:execution_path, :run_id, :session, :payloads)
    attr_reader :contract

    def initialize(contract_path: nil, execution_log: EventLog.new)
      @contract = Logs::ContractFile.new(contract_path || DEFAULT_CONTRACT, "artifact", ContractError).read
      @execution_log = execution_log
      @rules = Logs::ArtifactRules.new(contract, execution_log: execution_log)
      rules.validate_contract!
    end

    def version = contract.fetch("artifact_contract_version")
    def read(path, allow_empty: false) = journal(path).read(allow_empty: allow_empty)
    def validate_event!(event) = rules.schema.validate(event)

    def validate_file!(path, execution_path:)
      validate_sequence!(read(path, allow_empty: true), execution_events: execution_log.validate_file!(execution_path), artifact_path: path)
    end

    def validate_sequence!(events, execution_events:, artifact_path:, required_outcomes: [])
      sequence(execution_events, integrity: Logs::ArtifactIntegrity.new(artifact_path))
        .replay(events, version: version, required_outcomes: required_outcomes)
    end

    def inspect_sequence!(events, execution_events:, artifact_path:)
      sequence(execution_events, integrity: Logs::ArtifactReferences.new(artifact_path)).replay(events, version: version)
    end

    # The compatibility boundary still accepts the original individual keywords.
    def store(path, **input)
      request = Payload.new(**input)
      blob = build_blob(path, request: request)
      emit_blob(path, request: request, blob: blob, payload: blob.payload)
    end

    def check(path, **input)
      request = Payload.new(**input)
      payload = build_blob(path, request: request).payload
      verify_proposed(path, batch: batch_for(request, payload: payload))
    end

    def emit(path, payload:, **destination) = emit_many(path, **destination, payloads: [payload]).first

    def emit_many(path, payloads:, **destination)
      request = Batch.new(**destination, payloads: payloads)
      raise ContractError, "artifact payloads must be a non-empty array" unless payloads.is_a?(Array) && payloads.any?
      payloads.each { |payload| rules.schema.validate_payload(payload) }
      journal(path).locked { append_batch(path, request: request) }
    end

    private

    attr_reader :execution_log, :rules

    def journal(path) = Logs::JournalFile.new(path, format: FORMAT, directory_mode: 0o700)

    def sequence(events, integrity:)
      Logs::ArtifactSequence.new(rules, execution: Logs::ArtifactExecution.new(events), integrity: integrity)
    end

    def build_blob(path, request:) = Logs::ArtifactBlob.new(path, metadata: request.metadata, content: request.content)

    def emit_blob(path, request:, blob:, payload:)
      blob.write
      emit(path, execution_path: request.execution_path, run_id: request.run_id, session: request.session, payload: payload)
    rescue StandardError
      blob.cleanup
      raise
    end

    def batch_for(request, payload:)
      Batch.new(execution_path: request.execution_path, run_id: request.run_id, session: request.session, payloads: [payload])
    end

    def verify_proposed(path, batch:)
      rules.schema.validate_payload(batch.payloads.first)
      events = read(path, allow_empty: true)
      execution = execution_log.validate_file!(batch.execution_path)
      validate_proposed(envelope(batch).additions(batch.payloads, after: events.length).first, history: events, execution: execution, path: path)
      true
    end

    def validate_proposed(event, history:, execution:, path:)
      context = Logs::ArtifactExecution.new(execution)
      context.validate_live!([event])
      validate_sequence!(history, execution_events: execution, artifact_path: path)
      validate_event!(event)
      rules.validate_artifact!(event, execution: context)
    end

    def append_batch(path, request:)
      events = read(path, allow_empty: true)
      execution = execution_log.validate_file!(request.execution_path)
      validate_batch(path, execution: execution, events: events, payloads: request.payloads)
      append_checked(path, execution: execution, events: events, additions: envelope(request).additions(request.payloads, after: events.length))
    end

    def validate_batch(path, execution:, events:, payloads:)
      validate_sequence!(events, execution_events: execution, artifact_path: path)
      Logs::ArtifactExecution.new(execution).validate_live!(payloads)
    end

    def append_checked(path, execution:, events:, additions:)
      validate_sequence!(events + additions, execution_events: execution, artifact_path: path)
      append!(path, additions)
      additions
    end

    # StoredArtifactLog mirrors the checked event and blob at this boundary.
    def append!(*batch)
      write = Logs::JournalAppend.new(*batch)
      journal(write.path).append(write.rows)
    end

    def envelope(request) = Logs::EventEnvelope.new(version, Logs::RunIdentity.new(request.run_id, request.session))
  end
end
