# frozen_string_literal: true

module Giraffe
  # A cancellation can arrive while the writer is syncing its last record.
  # Both parties try to settle it after releasing their own locks. Whichever
  # holds the writer lock checks the latest state before appending anything.
  class WriterLock
    def initialize(run)
      @run = run
      @path = File.join(run.directory, "harness.lock")
      @marker = File.join(run.directory, "cancel.request")
      @claimed = false
    end

    def synchronize(revision, &action)
      run.check_writable!
      exclusive(revision, &action)
    ensure
      settle if claimed && requested?
    end

    def requested? = File.exist?(marker) && !published?

    def cancel(revision)
      run.check_writable!
      request(revision)
      settle
    end

    private

    attr_reader :run, :path, :marker, :claimed

    def exclusive(revision)
      File.open(path, File::RDWR | File::CREAT | File::NOFOLLOW, 0o600) do |lock|
        claim(lock, revision: revision)
        yield
      end
    end

    def claim(lock, revision:)
      raise RunLocked, "this run already has an active harness" unless lock.flock(File::LOCK_EX | File::LOCK_NB)
      run.reload!.expect!(revision)
      @claimed = true
    end

    # Hold the journal's shared lock across the revision check and marker
    # creation so an append cannot slip between them.
    def request(revision)
      LocalStore.read_states(run.path) do |rows|
        run.reload!(rows).expect!(revision)
        check_cancellable!
        mark_cancelled
      end
    end

    def mark_cancelled
      File.write(marker, "cancel\n", mode: "wx", perm: 0o600)
    rescue Errno::EEXIST
      # A concurrent cancellation already installed the same marker.
      raise unless File.file?(marker) && !File.symlink?(marker)
    end

    def settle
      exclusive(nil) { record_cancellation }
    rescue RunLocked
      nil
    end

    def record_cancellation
      return if %w[cancelled planned verified delivered].include?(run.state["status"]) || published?
      run.update(status: "cancelled", error: "Cancellation requested by the operator")
      # Restore uses the last complete checkpoint. A live status or local
      # cancellation marker alone cannot stop the restored writer.
      run.sync
    end

    def check_cancellable!
      raise Error, "a published run cannot be cancelled" if published?
      raise Error, "a finished workflow cannot be cancelled" if %w[planned verified].include?(run.state["status"])
    end

    # A draft is final only for a run that chose to stop there. A run that
    # continues through the post-PR gates stays cancellable until delivered.
    def published?
      return true if run.state["status"] == "delivered"
      return true if run.state["status"] == "draft_pr"
      return false if continuing?
      run.events.any? { |event| event["e"] == "publish" }
    end

    def continuing? = run.workflow&.dig("finish") == "DONE"
  end
end
