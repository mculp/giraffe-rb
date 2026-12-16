# frozen_string_literal: true

require "digest"
require_relative "errors"
require_relative "run_state"
require_relative "state_journal"
require_relative "store"
require_relative "sync_failure"
require_relative "mirror_scrub"
require_relative "backends"

module Giraffe
  # Local journals are authoritative on the execution host. The journals themselves are the outbox:
  # rebuilding a sync batch never depends on a separate queue entry surviving a crash.
  class LocalStore
    # A write refused because its destination is not the run's frozen one.
    class MismatchedDestination < Error
      attr_reader :code

      def initialize(message, code)
        super(message)
        @code = code
      end
    end

    attr_reader :path, :run_id

    # A run's file beside its event log, named by `suffix` in place of the log's extension.
    def self.sibling(path, suffix) = path.sub(/\.jsonl\z/, suffix)

    def self.read_states(path)
      File.open(sibling(path, ".state.jsonl")) do |file|
        file.flock(File::LOCK_SH)
        rows = file.each_line.map { |line| JSON.parse(line) }
        block_given? ? yield(rows) : rows
      end
    rescue JSON::ParserError
      raise Error, "local state journal is damaged; recover from the last mirrored checkpoint"
    end

    # Mirrors to `backend` as it goes. Without one the run stays local.
    # `guard` is called before every remote write and says whether the configured destination is still the one the run
    # froze at start. A mirrored store writes remotely only while it does.
    def initialize(path:, run_id:, backend: nil, guard: nil)
      @path, @run_id, @backend, @guard = path, run_id, backend, guard
      @state_journal = StateJournal.new
    end

    def event_log = @event_log ||= PrGraph::StoredEventLog.new(self)
    def artifact_log = @artifact_log ||= PrGraph::StoredArtifactLog.new(self, execution_log: event_log)
    def failure_log = @failure_log ||= PrGraph::StoredFailureLog.new(self, execution_log: event_log)
    def coordinator(session:, **adapters)
      LiveCoordinator.new(self, execution_path: path, run_id: run_id, session: session,
                              event_log: event_log, artifact_log: artifact_log, failure_log: failure_log, **adapters)
    end

    def read_states
      File.open(sibling(".state.jsonl")) { |file| file.flock(File::LOCK_SH); @state_journal.read(file) }
    rescue JSON::ParserError
      raise Error, "local state journal is damaged; recover from the last mirrored checkpoint"
    end

    def append_state(content) = append_state_after_read { content }

    # Reads the journal and appends under one exclusive lock, so no other writer (a harness save,
    # a workflow edit) can land a row between the read and the append. The block receives the rows
    # and returns the row to append; raising from it appends nothing.
    def append_state_after_read(&)
      content = File.open(sibling(".state.jsonl"), File::RDWR | File::CREAT | File::APPEND, 0o600) { |file| append_locked(file, &) }
      commit_live(content) if content
      content
    rescue JSON::ParserError
      raise Error, "local state journal is damaged; recover from the last mirrored checkpoint"
    end

    def sync_status
      target = sibling(".sync.json")
      File.exist?(target) ? JSON.parse(File.read(target, encoding: Encoding::UTF_8)) : {"mode" => mirrored? ? "mirrored" : "local", "synced" => false}
    end

    def sync(state)
      return {"mode" => "local", "synced" => false} unless mirrored?
      verify_destination!
      logs = {
        PrGraph::Shapes::EVENT_LOG => event_log.validate_file!(path),
        PrGraph::Shapes::ARTIFACT_LOG => artifact_log.read(sibling(".artifacts.jsonl"), allow_empty: true),
        PrGraph::Shapes::FAILURE_LOG => failure_log.read(sibling(".failures.jsonl"), allow_empty: true)
      }
      coordinator(session: state.fetch("session")).snapshot
      # Evidence before the log rows referring to it. The remote copy may be ahead of the last fully
      # synced checkpoint if an earlier sync was interrupted; matching writes are safe to repeat.
      logs.fetch(PrGraph::Shapes::ARTIFACT_LOG).select { |row| row["e"] == "artifact" }.group_by { |row| row["family"] }.each do |family, rows|
        kind = PrGraph::Shapes.family_kind(family)
        held = remote.read_records(kind)
        rows.each do |row|
          bytes = File.read(File.join(File.dirname(path), row.fetch("content_ref")))
          content = {"record" => row, "content" => bytes}
          next if held.include?(content)
          remote.commit_evidence(row, bytes)
        end
      end
      held = remote.read_records(PrGraph::Shapes::MANIFEST)
      manifests = Dir.glob(sibling(".coordinator/*.json")).sort.to_h do |file|
        name = File.basename(file)
        scrubbed = MirrorScrub.manifest(File.read(file, encoding: Encoding::UTF_8))
        existing = MirrorScrub.reconcile_manifest(held: held, name: name, scrubbed: scrubbed, backend: @backend)
        remote.commit_manifest(name, scrubbed) unless existing
        [name, existing || scrubbed]
      end
      logs.each do |kind, rows|
        held_rows = remote.read_records(kind).flat_map { |row| row.fetch("events") }.uniq
        raise Error, "#{@backend} history diverges from this local run" unless held_rows.all? { |row| rows.include?(row) }
        rows.each { |row| commit_row(kind, row) unless held_rows.include?(row) }
      end
      checkpoint = {"logs" => logs.transform_values(&:length), "manifests" => manifests.transform_values { |text| Digest::SHA256.hexdigest(text) }}
      chain = workflow_chain_at(state)
      checkpoint["workflow_chain"] = chain if chain.size > 1
      scrubbed = MirrorScrub.state(state).except("workflow_revision")
      remote_state = scrubbed.merge("runtime" => scrubbed.fetch("runtime").merge("sync_checkpoint" => checkpoint))
      unless MirrorScrub.equivalent_checkpoint?(held: remote.read_records(PrGraph::Shapes::HARNESS), remote_state: remote_state)
        remote.commit(kind: PrGraph::Shapes::HARNESS, content: remote_state, precedence: state.fetch("revision"), correlation: run_id)
      end
      write_sync_status({"mode" => "mirrored", "synced" => true, "revision" => state["revision"], "event_seq" => logs[PrGraph::Shapes::EVENT_LOG].length})
    rescue StandardError => error
      write_sync_status({"mode" => "mirrored", "synced" => false}.merge(SyncFailure.describe(error)))
    end

    # What the Stored logs call to append: the journal takes the rows first, then the backend, and a row the
    # backend misses waits for the next sync.
    def append(kind, _path, events, evidence: {})
      yield
      live do
        evidence.each { |record, bytes| remote.commit_evidence(record, bytes) }
        events.each { |row| commit_row(kind, row) }
      end
    end

    def live_manifest(file)
      live { remote.commit_manifest(File.basename(file), MirrorScrub.manifest(File.read(file, encoding: Encoding::UTF_8))) }
    end

    private

    def append_locked(file)
      file.flock(File::LOCK_EX)
      content = yield(@state_journal.read(file))
      write_row(file, content) if content
      content
    end

    # Build the workflow chain from the exact journal prefix up to `state`'s revision so a concurrent
    # live edit landing during mirror uploads never mismatches the checkpoint snapshot.
    def workflow_chain_at(state)
      rows = read_states.select { |row| row.fetch("revision") <= state.fetch("revision") }
      chain = RunState.workflow_chain(rows)
      ok = chain.last["snapshot"] == state.dig("config", "workflow_snapshot") && chain.last["revision"] == state["workflow_revision"]
      raise Error, "checkpoint workflow chain does not match synced state" unless ok
      chain
    end

    def write_row(file, content)
      json = JSON.generate(content)
      reason = PrGraph::ContentScan.violation(content, json)
      raise UnstorableContent, "state was not stored: #{reason}" if reason
      flush_row(file, json)
      @state_journal.record(file, content)
    end

    def flush_row(file, json)
      file.write(json + "\n")
      file.flush
      file.fsync
    end

    def commit_live(content)
      live do
        remote.commit(kind: PrGraph::Shapes::HARNESS_LIVE, content: content.slice(*PrGraph::Shapes::HARNESS_LIVE_FIELDS),
                      precedence: content.fetch("revision"), correlation: run_id)
      end
    end

    def sibling(suffix) = self.class.sibling(path, suffix)
    def mirrored? = !@backend.nil?

    # Refuses before any remote is built or written when the destination is not the one frozen at run start.
    def verify_destination!
      return if @guard.nil? || @guard.call
      raise MismatchedDestination.new("destination does not match the backend and context frozen at run start; nothing was written", "incomplete_sync")
    end

    def remote
      @remote ||= PrGraph::Store.new(backend: @backend, run_id: run_id).open!
    end

    # A row's transition ID derives from its content, so a retry after a lost acknowledgement cannot add it twice.
    def commit_row(kind, row)
      digest = Digest::SHA256.hexdigest(JSON.generate(row.sort.to_h))
      uuid = [digest[0, 8], digest[8, 4], digest[12, 4], digest[16, 4], digest[20, 12]].join("-")
      remote.commit(kind: kind, content: {"transition_id" => uuid, "events" => [row]}, precedence: row.fetch("seq"), correlation: run_id)
    end

    def live(&block)
      return unless mirrored?
      guarded { write_sync_status({"mode" => "mirrored", "synced" => false, "pending_checkpoint" => true}); block.call }
    end

    def guarded
      verify_destination!
      yield
    rescue StandardError => error
      write_sync_status({"mode" => "mirrored", "synced" => false}.merge(SyncFailure.describe(error)))
    end

    def write_sync_status(status)
      target = sibling(".sync.json")
      temporary = "#{target}.tmp"
      File.open(temporary, "w", 0o600) { |file| file.write(JSON.generate(status)); file.flush; file.fsync }
      File.rename(temporary, target)
      status
    end
  end

  class LiveCoordinator < PrGraph::Coordinator
    def initialize(store, **options) = (@store = store; super(**options))
    private
    def write_manifest!(path, manifest)
      super
      @store.live_manifest(path)
    end
  end
end
