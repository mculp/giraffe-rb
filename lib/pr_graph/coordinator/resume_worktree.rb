# frozen_string_literal: true

module PrGraph
  class Coordinator
    class ResumeWorktree
      include Component

      def validate_open_reader_worktrees!(state)
        runtime.attempt_index.open_attempts(state).each do |attempt|
          next if attempt["node"] == runtime.run_policy.writer_node

          lease = state.dig("manifests", attempt["attempt_id"], "lease")
          validate_reader!(lease, node: attempt["node"]) if lease && lease["worktree"]
        end
      end

      def resume_git_projection(state, explicit_worktree:)
        latest = latest_build(state)
        manifest = latest && state.dig("manifests", latest["attempt_id"])
        path = explicit_worktree || manifest&.dig("lease", "worktree")
        return writer_projection(path) if latest && latest["state"] == "open"

        current_projection(state, path: path, manifest: manifest)
      end

      private

      def latest_build(state)
        writer = runtime.run_policy.writer_node
        attempts = state.fetch("attempts").values.select { |attempt| attempt["node"] == writer }
        attempts.max_by { |attempt| attempt.fetch("start_seq") }
      end

      def validate_reader!(lease, node:)
        current = runtime.worktree.git_fingerprint(lease.fetch("worktree"))
        error!("open #{node} worktree changed outside BUILD; resume refused") unless current == lease.fetch("fingerprint")
      end

      def writer_projection(path)
        {"state" => "write_in_progress", "worktree" => path && runtime.worktree.git_fingerprint(path)}
      end

      def current_projection(state, path:, manifest:)
        candidate = runtime.artifact_index.current_candidate(state)
        return {"state" => "not_applicable", "worktree" => path} unless candidate
        return {"state" => "unavailable", "reason" => "no persisted or supplied worktree"} unless path

        fingerprint = verify_current!(path, candidate: candidate, expected_common: manifest&.dig("result", "final_fingerprint", "common_git_dir"))
        {"state" => "current", "worktree" => fingerprint}
      end

      def verify_current!(path, candidate:, expected_common:)
        fingerprint = runtime.worktree.git_fingerprint(path)
        error!("resume worktree contains uncommitted changes outside BUILD") unless fingerprint.fetch("clean")
        error!("resume worktree HEAD does not match current candidate") unless fingerprint.fetch("head") == candidate
        error!("resume worktree belongs to a different Git repository") if expected_common && fingerprint["common_git_dir"] != expected_common
        fingerprint
      end
    end
  end
end
