# frozen_string_literal: true

require_relative "workflows/contract"

module Giraffe
  # What each attempt of a node ran with: the workflow definition, the settings that applied to the node, and the
  # digests of the evidence it read from earlier steps. Kept in run state by attempt id, so a past attempt can say
  # what it used even after the workflow or the evidence has changed.
  module AttemptProvenance
    SECTION = "attempt_provenance"
    KEYS = %w[definition settings_sha256 evidence_digests].freeze

    # Writes the record once per attempt; a step run again after a crash finds it and leaves it as it was.
    def self.record(run, node:, attempt:, settings:)
      return if run.state.fetch("runtime").fetch(SECTION, {}).key?(attempt)
      run.checkpoint_entry(SECTION, key: attempt, value: describe(run, node: node, settings: settings))
    end

    # Records an artifact digest actually read during an open attempt, without overwriting earlier reads.
    def self.record_read(run, attempt:, record:)
      return unless attempt && record && run.respond_to?(:checkpoint_entry)
      entry = run.state.fetch("runtime").fetch(SECTION, {})[attempt]
      return unless entry && !entry["evidence_digests"].key?(record["family"])
      updated = entry["evidence_digests"].merge(record["family"] => record["content_sha256"])
      run.checkpoint_entry(SECTION, key: attempt, value: entry.merge("evidence_digests" => updated))
    end

    def self.describe(run, node:, settings:)
      plan = run.respond_to?(:workflow) ? run.workflow : run.state.dig("config", "workflow_snapshot")
      {"definition" => definition(plan), "settings_sha256" => Workflows::Contract.digest(settings || {}),
       "evidence_digests" => evidence(run, node: node)}
    end

    def self.definition(plan)
      return {"id" => "default", "digest" => Workflows::Contract::SIGNATURE} unless plan
      {"id" => plan["id"], "digest" => plan["digest"]}
    end

    # The content digest of each current artifact the node's prerequisites left, by family.
    def self.evidence(run, node:)
      parents = Workflows::Contract::DEPENDENCIES.fetch(node, [])
      return {} if parents.empty? || !run.respond_to?(:coordinator) || !run.coordinator
      run.coordinator.snapshot.fetch("artifacts").select { |row| parents.include?(row["node"]) && row["status"] == "current" }
         .to_h { |row| [row["family"], row["content_sha256"]] }
    end

    # The rows of a graph view, each past attempt carrying what it used.
    def self.expose(run, row:)
      records = run.state.fetch("runtime", {}).fetch(SECTION, {})
      attempts = row["attempts"].map { |attempt| attempt.merge(records.fetch(attempt["attempt_id"], {}).slice(*KEYS)) }
      row.merge("attempts" => attempts)
    end
  end
end
