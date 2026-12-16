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
    Destination = Data.define(:execution_path, :run_id, :session)
    Payload = Data.define(:destination, :metadata, :content)
    Batch = Data.define(:destination, :payloads)
    Source = Data.define(:execution_events, :artifact_path)
    Context = Data.define(:path, :events, :execution)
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

    def validate_sequence!(events, required_outcomes: [], **source)
      target = Source.new(**source)
      sequence(target.execution_events, integrity: Logs::ArtifactIntegrity.new(target.artifact_path))
        .replay(events, version: version, required_outcomes: required_outcomes)
    end

    def inspect_sequence!(events, **source)
      target = Source.new(**source)
      sequence(target.execution_events, integrity: Logs::ArtifactReferences.new(target.artifact_path)).replay(events, version: version)
    end

    # The compatibility boundary still accepts the original individual keywords.
    def store(path, metadata:, content:, **destination)
      request = Payload.new(destination: Destination.new(**destination), metadata: metadata, content: content)
      blob = build_blob(path, request: request)
      emit_blob(path, request: request, blob: blob, payload: blob.payload)
    end

    def check(path, metadata:, content:, **destination)
      request = Payload.new(destination: Destination.new(**destination), metadata: metadata, content: content)
      payload = build_blob(path, request: request).payload
      verify_proposed(path, batch: Batch.new(destination: request.destination, payloads: [payload]))
    end

    def emit(path, payload:, **destination) = emit_many(path, **destination, payloads: [payload]).first

    def emit_many(path, payloads:, **destination)
      request = Batch.new(destination: Destination.new(**destination), payloads: payloads)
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
      emit(path, **request.destination.to_h, payload: payload)
    rescue StandardError
      blob.cleanup
      raise
    end

    def read_context(path, destination:) = Context.new(path: path, events: read(path, allow_empty: true), execution: execution_log.validate_file!(destination.execution_path))
    def validate_context!(context, events: context.events) = validate_sequence!(events, execution_events: context.execution, artifact_path: context.path)

    def verify_proposed(path, batch:)
      rules.schema.validate_payload(batch.payloads.first)
      context = read_context(path, destination: batch.destination)
      validate_proposed(envelope(batch.destination).additions(batch.payloads, after: context.events.length).first, context: context)
      true
    end

    def validate_proposed(event, context:)
      execution = Logs::ArtifactExecution.new(context.execution)
      execution.validate_live!([event])
      validate_context!(context)
      validate_event!(event)
      rules.validate_artifact!(event, execution: execution)
    end

    def append_batch(path, request:)
      context = read_context(path, destination: request.destination)
      validate_batch(context, payloads: request.payloads)
      append_checked(context, additions: envelope(request.destination).additions(request.payloads, after: context.events.length))
    end

    def validate_batch(context, payloads:)
      validate_context!(context)
      Logs::ArtifactExecution.new(context.execution).validate_live!(payloads)
    end

    def append_checked(context, additions:)
      validate_context!(context, events: context.events + additions)
      append!(context.path, additions)
      additions
    end

    # StoredArtifactLog mirrors the checked event and blob at this boundary.
    def append!(*batch)
      write = Logs::JournalAppend.new(*batch)
      journal(write.path).append(write.rows)
    end

    def envelope(destination) = Logs::EventEnvelope.new(version, Logs::RunIdentity.new(destination.run_id, destination.session))
  end
end
