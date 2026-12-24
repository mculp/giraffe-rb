# frozen_string_literal: true

require "digest"
require "fileutils"
require "set"
require_relative "hydration_extras"
require_relative "hydration_stage"

module PrGraph
  class StoreHydration
    def initialize(records, logs:, run_id:)
      @records = records
      @logs = logs
      @run_id = run_id
    end

    def restore(path)
      HydrationStage.new(path).hydrate(records) { |execution_path| validate!(execution_path) }
    end

    private

    attr_reader :records, :logs, :run_id

    def validate!(execution_path)
      events = validate_journals(execution_path)
      Coordinator.new(execution_path: execution_path, run_id: run_id, session: events.first.fetch("session")).snapshot
    rescue ContractError => error
      raise Store::Error, "the stored run is not a valid run: #{error.message}"
    end

    def validate_journals(execution_path)
      events = logs.event_log.validate_file!(execution_path)
      logs.artifact_log.validate_file!(execution_path.sub(/\.jsonl\z/, ".artifacts.jsonl"), execution_path: execution_path)
      logs.failure_log.validate_file!(execution_path.sub(/\.jsonl\z/, ".failures.jsonl"), execution_events: events)
      events
    end
  end

  class HydrationRecords
    Snapshot = Data.define(:journals, :blobs, :manifests, :tool_outputs, :calls, :state) do
      def counts
        {"events" => journals.fetch(".jsonl").length, "artifacts" => journals.fetch(".artifacts.jsonl").length,
         "failures" => journals.fetch(".failures.jsonl").length, "blobs" => blobs.length, "manifests" => manifests.length,
         "tool_outputs" => tool_outputs.length, "calls" => calls.length}
      end
    end

    def initialize(records, basename:)
      @records = records
      @basename = basename
    end

    def read
      checkpoint = state&.dig("runtime", "sync_checkpoint")
      journals = read_journals(checkpoint)
      tool_outputs, calls = HydrationExtras.new(records).read(checkpoint)
      Snapshot.new(journals: journals, blobs: blobs_for(journals.fetch(".artifacts.jsonl")), state: state,
                   manifests: manifests_for(journals.fetch(".jsonl"), checkpoint: checkpoint), tool_outputs: tool_outputs, calls: calls)
    end

    private

    attr_reader :records, :basename

    def state = @state ||= records.latest_checkpoint

    def read_journals(checkpoint)
      events = synced_rows(Store::EVENT_LOG, checkpoint: checkpoint)
      raise Store::Error, "#{records} holds no #{Store::EVENT_LOG} for run #{records.run_id}" if events.empty?
      {".jsonl" => events, ".artifacts.jsonl" => synced_rows(Store::ARTIFACT_LOG, checkpoint: checkpoint),
       ".failures.jsonl" => synced_rows(Store::FAILURE_LOG, checkpoint: checkpoint)}
    end

    def synced_rows(kind, checkpoint:)
      rows = transitions(kind)
      return rows unless checkpoint
      count = checkpoint.fetch("logs").fetch(kind)
      raise Store::Error, "synced #{kind} rows are missing" if rows.length < count
      rows.first(count)
    end

    def transitions(kind)
      grouped = records.contents(kind).group_by { |row| row.fetch("transition_id") }
      grouped.values.flat_map { |rows| unique_transition(rows, kind: kind).fetch("events") }.sort_by { |event| event.fetch("seq") }
    end

    def unique_transition(rows, kind:)
      return rows.first if rows.all? { |row| row == rows.first }
      raise Store::Error, "#{kind} holds two different transitions with ID #{rows.first.fetch('transition_id')}"
    end

    def blobs_for(events)
      held = records.evidence
      events.select { |event| event["e"] == "artifact" }.to_h do |event|
        [blob_ref(event), held[event.fetch("artifact_id")] || missing_blob!(event)]
      end
    end

    def blob_ref(event)
      id = event.fetch("artifact_id")
      raise Store::Error, "artifact #{id.inspect} is not a UUID, so it cannot name a file" unless id.to_s.match?(Store::ARTIFACT_ID)
      ref = "#{basename}.artifacts/#{id}.blob"
      raise Store::Error, "artifact #{id} was stored as #{event['content_ref']}; hydrate to a file named #{basename}.jsonl" unless event["content_ref"] == ref
      ref
    end

    def missing_blob!(event) = raise(Store::Error, "artifact #{event.fetch('artifact_id')} has no stored content")

    def manifests_for(events, checkpoint:)
      attempts = events.select { |event| event["e"] == "node" }.to_set { |event| event["attempt_id"] }
      held = records.contents(Store::MANIFEST).each_with_object({}) { |row, result| collect_manifest(row, attempts: attempts, into: result) }
      checkpoint ? synced_manifests(held, expected: checkpoint.fetch("manifests")) : held
    end

    def collect_manifest(row, attempts:, into:)
      name = row.fetch("name")
      match = Store::MANIFEST_NAME.match(name) or raise Store::Error, "#{Store::MANIFEST} holds a manifest with an unusable name"
      return unless attempts.include?(match[:attempt])
      raise Store::Error, "#{Store::MANIFEST} holds two different manifests named #{name}" if into.key?(name) && into[name] != row["text"]
      into[name] = row.fetch("text")
    end

    def synced_manifests(held, expected:)
      selected = held.slice(*expected.keys)
      actual = selected.transform_values { |text| Digest::SHA256.hexdigest(text) }
      raise Store::Error, "synced coordinator manifests are missing or changed" unless actual == expected
      selected
    end
  end
end
