# frozen_string_literal: true

require "digest"

module Giraffe
  # Null mirror used for local-only runs where no remote backend is configured.
  class NoMirror
    def initialize(path) = (@status_file = LocalSyncFile.new(path))

    def status = status_file.read(default: unsynced)
    def destination = nil
    def commit_state(_content) = nil
    def commit_events(_batch, evidence:) = nil
    def commit_manifest(_file) = nil
    def sync = unsynced

    private

    attr_reader :status_file

    def unsynced = {"mode" => "local", "synced" => false}
  end

  class LiveMirror
    DEFAULT_GUARD = -> { true }

    def initialize(path, run_id:, backend:, guard: DEFAULT_GUARD)
      @status_file = LocalSyncFile.new(path)
      @run_id, @backend, @guard = run_id, backend, guard
    end

    def status = status_file.read(default: unsynced)
    def read_records(kind) = remote.read_records(kind)
    def supports_kind?(kind) = remote.supports_kind?(kind)
    def commit_evidence(*evidence) = remote.commit_evidence(*evidence)
    def destination = backend

    def commit_state(content)
      live do
        remote.commit(kind: PrGraph::Shapes::HARNESS_LIVE, content: content.slice(*PrGraph::Shapes::HARNESS_LIVE_FIELDS),
                      precedence: content.fetch("revision"), correlation: run_id)
      end
    end

    def commit_events(batch, evidence:)
      live do
        evidence.each { |row, bytes| commit_evidence(row, bytes) }
        batch.events.each { |row| commit_row(row, kind: batch.kind) }
      end
    end

    def commit_manifest(file)
      live { remote.commit_manifest(File.basename(file), MirrorScrub.manifest(File.read(file, encoding: Encoding::UTF_8))) }
    end

    def publish_manifest(name, text:) = remote.commit_manifest(name, text)
    def publish_tool_output(name, sha256:, text:) = remote.commit_tool_output(name, sha256: sha256, text: text)
    def commit_call(seq, digest:, entry:) = remote.commit_call(seq, digest: digest, entry: entry)
    def sync = guarded { status_file.write(yield) }

    def publish_checkpoint(content, revision:)
      remote.commit(kind: PrGraph::Shapes::HARNESS, content: content, precedence: revision, correlation: run_id)
    end

    # The transition ID depends on the row so retries after a lost acknowledgment are idempotent.
    def commit_row(row, kind:)
      remote.commit(kind: kind, content: {"transition_id" => transition_id(row), "events" => [row]},
                    precedence: row.fetch("seq"), correlation: run_id)
    end

    private

    attr_reader :status_file, :run_id, :backend, :guard

    def unsynced = {"mode" => "mirrored", "synced" => false}
    def remote = @remote ||= PrGraph::Store.new(backend: backend, run_id: run_id).open!

    def live
      guarded do
        status_file.write(unsynced.merge("pending_checkpoint" => true))
        yield
      end
    end

    def guarded
      verify_destination!
      yield
    rescue StandardError => error
      status_file.write(unsynced.merge(SyncFailure.describe(error)))
    end

    def verify_destination!
      return if guard.call
      raise LocalStore::MismatchedDestination.new("destination does not match the backend and context frozen at run start; nothing was written", "incomplete_sync")
    end

    def transition_id(row)
      digest = Digest::SHA256.hexdigest(JSON.generate(row.sort.to_h))
      [digest[0, 8], digest[8, 4], digest[12, 4], digest[16, 4], digest[20, 12]].join("-")
    end
  end
end
