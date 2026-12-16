# frozen_string_literal: true

require "securerandom"
require "set"

module PrGraph
  class StoredTransitions
    Append = Data.define(:kind, :path, :events) do
      def key = [kind, path]
      def next_seq = events.first.fetch("seq")

      def attempt_id
        events.lazy.flat_map { |event| event.values_at("attempt_id", "from_attempt_id", "source_attempt_id") }
          .find { |value| value.is_a?(String) }
      end
    end

    def initialize(records)
      @records = records
      @in_step = Set.new
    end

    # Deleting the key makes the next append check the remote head after a failed local write.
    def append(batch, evidence:)
      ensure_in_step!(batch) unless in_step.delete?(batch.key)
      persist(batch, evidence: evidence)
      yield
      in_step << batch.key
    end

    private

    attr_reader :records, :in_step

    def persist(batch, evidence:)
      ensure_held!(named_artifacts(batch.events))
      evidence.each { |record, bytes| records.commit_evidence(record, bytes) }
      records.commit(kind: batch.kind, content: {"transition_id" => SecureRandom.uuid, "events" => batch.events},
                     precedence: batch.next_seq, correlation: batch.attempt_id || records.run_id)
    end

    def ensure_in_step!(batch)
      held = records.contents(batch.kind).flat_map { |content| content.fetch("events") }.map { |event| event.fetch("seq") }.max
      return if held.nil? || held < batch.next_seq
      raise Store::Error, "#{batch.path} is behind #{records}: #{batch.kind} holds sequence #{held} and the next local sequence is #{batch.next_seq}. " \
                          "Hydrate the run from #{records} into a new path instead of appending here"
    end

    def named_artifacts(events)
      added = events.select { |event| event["e"] == "artifact" }.map { |event| event["artifact_id"] }
      events.flat_map { |event| references(event) }.compact.uniq - added
    end

    def references(event)
      case event["e"]
      when "finding" then event["artifact_ids"]
      when "link" then event.values_at("from_artifact_id", "to_artifact_id")
      end
    end

    def ensure_held!(ids)
      return if ids.empty?
      missing = ids - records.evidence.keys
      raise Store::Error, "the store holds no content for artifact #{missing.join(', ')}, which a transition names" if missing.any?
    end
  end
end
