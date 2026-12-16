# frozen_string_literal: true

module PrGraph
  class Coordinator
    class RunLock
      include Component

      def with_lock
        FileUtils.mkdir_p(runtime.coordinator_dir, mode: 0o700)
        File.open(lock_path, File::WRONLY | File::CREAT, 0o600) do |lock|
          lock.flock(File::LOCK_EX)
          yield
        end
      end

      # Holds the same exclusive lock `start` holds across workflow admission and lease creation
      # (never the harness lock), and yields the current graph state. A workflow edit made inside
      # the block is therefore serialized with admission to any node.
      def with_admission_lock
        with_lock { yield runtime.run_state.load_state }
      end

      # Project recorded transitions only. An observer must never run Git against
      # a path from a lease, create a lock file, or contact an external service.
      def recorded_view(verify_blobs: true)
        return project_recorded(verify_blobs: verify_blobs) unless File.exist?(lock_path)

        with_read_lock { project_recorded(verify_blobs: verify_blobs) }
      end

      private

      def lock_path
        "#{runtime.execution_path}.coordinator.lock"
      end

      def with_read_lock
        File.open(lock_path, "r") do |lock|
          lock.flock(File::LOCK_SH)
          yield
        end
      end

      def project_recorded(verify_blobs:)
        state = runtime.run_state.load_state(verify_blobs: verify_blobs)
        runtime.run_view.recorded_projection(state, verify_blobs: verify_blobs)
      end
    end
  end
end
