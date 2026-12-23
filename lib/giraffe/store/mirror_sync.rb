# frozen_string_literal: true

require_relative "mirror_extras"

module Giraffe
  class MirrorSync
    EVENT_LOG = PrGraph::Shapes::EVENT_LOG
    ARTIFACT_LOG = PrGraph::Shapes::ARTIFACT_LOG
    FAILURE_LOG = PrGraph::Shapes::FAILURE_LOG
    MANIFEST = PrGraph::Shapes::MANIFEST
    HARNESS = PrGraph::Shapes::HARNESS

    def initialize(store, mirror:)
      @store = store
      @mirror = mirror
    end

    def publish(state)
      logs, graph = read_logs(state)
      checkpoint = write_journals(logs)
      extra_meta, updated_shas = MirrorExtras.new(store, mirror: mirror).publish(state)
      write_checkpoint(state, checkpoint: checkpoint.merge(extra_meta), graph: graph, updated_shas: updated_shas)
      {"mode" => "mirrored", "synced" => true, "revision" => state["revision"], "event_seq" => logs.fetch(EVENT_LOG).length}
    end

    private

    attr_reader :store, :mirror

    def read_logs(state)
      logs = {EVENT_LOG => store.event_log.validate_file!(store.path),
              ARTIFACT_LOG => store.artifact_log.read(sibling(".artifacts.jsonl"), allow_empty: true),
              FAILURE_LOG => store.failure_log.read(sibling(".failures.jsonl"), allow_empty: true)}
      [logs, store.coordinator(session: state.fetch("session")).snapshot]
    end

    def sibling(suffix) = RunFiles.new(store.path, suffix).path

    # The remote copy may be ahead of the last checkpoint after an interrupted sync.
    def write_journals(logs)
      write_evidence(logs.fetch(ARTIFACT_LOG))
      manifests = write_manifests
      logs.each { |kind, rows| write_rows(rows, kind: kind) }
      {"logs" => logs.transform_values(&:length), "manifests" => manifests.transform_values { |text| Digest::SHA256.hexdigest(text) }}
    end

    def write_evidence(rows)
      artifacts = rows.select { |row| row["e"] == "artifact" }.group_by { |row| row["family"] }
      artifacts.each do |family, members|
        held = mirror.read_records(PrGraph::Shapes.family_kind(family))
        members.each { |row| write_blob(row, held: held) }
      end
    end

    def write_blob(row, held:)
      bytes = File.read(File.join(File.dirname(store.path), row.fetch("content_ref")))
      mirror.commit_evidence(row, bytes) unless held.include?({"record" => row, "content" => bytes})
    end

    def write_manifests
      held = mirror.read_records(MANIFEST)
      Dir.glob(sibling(".coordinator/*.json")).sort.to_h { |path| reconcile_manifest(path, held: held) }
    end

    def reconcile_manifest(path, held:)
      name = File.basename(path)
      scrubbed = MirrorScrub.manifest(File.read(path, encoding: Encoding::UTF_8))
      existing = MirrorScrub.reconcile_manifest(held: held, name: name, scrubbed: scrubbed, backend: mirror.destination)
      mirror.publish_manifest(name, text: scrubbed) unless existing
      [name, existing || scrubbed]
    end

    def write_rows(rows, kind:)
      held = mirror.read_records(kind).flat_map { |row| row.fetch("events") }.uniq
      raise Error, "#{mirror.destination} history diverges from this local run" unless held.all? { |row| rows.include?(row) }
      rows.each { |row| mirror.commit_row(row, kind: kind) unless held.include?(row) }
    end

    def write_checkpoint(state, checkpoint:, graph:, updated_shas:)
      chain = workflow_chain_at(state)
      checkpoint["workflow_chain"] = chain if chain.size > 1
      remote_state = scrub_checkpoint(state, checkpoint: checkpoint, graph: graph, updated_shas: updated_shas)
      mirror.publish_checkpoint(remote_state, revision: state.fetch("revision")) unless already_synced?(remote_state)
    end

    def already_synced?(state)
      MirrorScrub.equivalent_checkpoint?(held: mirror.read_records(HARNESS), remote_state: state)
    end

    def scrub_checkpoint(state, checkpoint:, graph:, updated_shas:)
      scrubbed = MirrorScrub.state(state).except("workflow_revision")
      runtime = scrubbed.fetch("runtime").merge("sync_checkpoint" => checkpoint)
      runtime["workflow_progress"] = MirrorExtras.apply_output_shas(state, scrubbed: scrubbed, graph: graph, updated_shas: updated_shas) if updated_shas.any?
      scrubbed.merge("runtime" => runtime)
    end

    # A concurrent edit can add a row during uploads. Only the checkpoint's journal prefix belongs to it.
    def workflow_chain_at(state)
      rows = store.read_states.select { |row| row.fetch("revision") <= state.fetch("revision") }
      chain = RunState.workflow_chain(rows)
      ok = chain.last["snapshot"] == state.dig("config", "workflow_snapshot") && chain.last["revision"] == state["workflow_revision"]
      raise Error, "checkpoint workflow chain does not match synced state" unless ok
      chain
    end
  end
end
