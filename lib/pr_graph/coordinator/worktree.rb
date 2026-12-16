# frozen_string_literal: true

module PrGraph
  class Coordinator
    class Worktree
      include Component

      def verify_reader!(node, lease:)
        current = fingerprint_for(lease)
        validate_authority!(node, lease: lease, current: current) if current
        current
      end

      def verify_writer!(lease)
        current = fingerprint_for(lease)
        error!("BUILD must commit or remove all worktree changes before completion") if current && !current.fetch("clean")
        current
      end

      def fingerprint_for(lease)
        git_fingerprint(lease["worktree"]) if lease["worktree"]
      end

      def git_fingerprint(worktree)
        requested = File.realpath(worktree)
        verify_root!(requested)
        fingerprint(requested)
      rescue Errno::ENOENT => e
        error!("worktree fingerprint failed: #{e.message}")
      end

      def changed_paths(worktree, base:, candidate:)
        git_capture(worktree, arguments: ["diff", "--name-only", base, candidate]).split("\n")
      end

      private

      def validate_authority!(node, lease:, current:)
        error!("#{node} changed HEAD, index, or worktree without BUILD authority; use fail to record a red edge") unless current == lease["fingerprint"]
      end

      def verify_root!(requested)
        top = File.realpath(git_capture(requested, arguments: %w[rev-parse --show-toplevel]).strip)
        error!("worktree path resolves to #{top}, expected #{requested}") unless top == requested
      end

      def fingerprint(requested)
        common = git_capture(requested, arguments: %w[rev-parse --git-common-dir]).strip
        head = git_capture(requested, arguments: %w[rev-parse HEAD]).strip
        content = content_sha(requested)
        clean = git_capture(requested, arguments: %w[status --porcelain=v1 -z --untracked-files=all]).empty?
        {"worktree" => requested, "common_git_dir" => File.realpath(File.expand_path(common, requested)), "head" => head, "content_sha256" => content, "clean" => clean}
      end

      def content_sha(requested)
        index = git_capture(requested, arguments: %w[ls-files --stage -z])
        diff = git_capture(requested, arguments: %w[diff --binary HEAD --])
        untracked = git_capture(requested, arguments: %w[ls-files --others --exclude-standard -z]).split("\0")
        digest = Digest::SHA256.new.update(index).update("\0").update(diff)
        include_untracked(digest, paths: untracked, worktree: requested)
      end

      def include_untracked(digest, paths:, worktree:)
        paths.sort.each do |relative|
          type, content = untracked_content(relative, worktree: worktree)
          digest << "\0" << relative << "\0" << type << "\0" << content
        end
        digest.hexdigest
      end

      def untracked_content(relative, worktree:)
        full = File.expand_path(relative, worktree)
        error!("untracked path escapes worktree: #{relative}") unless full.start_with?("#{worktree}/")
        stat = File.lstat(full)
        [stat.ftype, stat.symlink? ? File.readlink(full) : File.binread(full)]
      end

      def git_capture(worktree, arguments:)
        stdout, stderr, status = Open3.capture3("git", "-C", worktree, *arguments)
        error!("git #{arguments.join(' ')} failed: #{stderr.strip}") unless status.success?
        stdout
      end
    end
  end
end
