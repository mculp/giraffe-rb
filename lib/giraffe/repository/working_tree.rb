# frozen_string_literal: true

require "digest"

module Giraffe
  class Repository
    # Working-tree fingerprint and changed-path inspection for Repository.
    class WorkingTree
      def initialize(repository)
        @repository = repository
      end

      def snapshot(repo)
        {"status" => status_without_runs(repo),
         "diff" => Digest::SHA256.hexdigest(repository.call(repo, "diff", "--binary", "HEAD", "--")),
         "index" => Digest::SHA256.hexdigest(repository.call(repo, "ls-files", "--stage"))}
      end

      def changed_paths(repo, raw:)
        entries = raw.split("\0")
        paths = []
        paths.concat(take_paths(entries)) until entries.empty?
        paths.compact
      end

      def file_states(repo, paths:)
        paths.to_h { |path| [path, file_state(File.join(repo, path))] }
      end

      private

      attr_reader :repository

      def status_without_runs(repo)
        raw = repository.call(repo, "status", "--porcelain=v1", "--untracked-files=all")
        raw.lines.reject { |line| line.match?(%r{\A\?\? (?:"?)(?:.+/)?\.giraffe/runs/}) }.join
      end

      # Takes the next entry off the list. A rename or copy is followed by an entry of its own for the path it came from.
      def take_paths(entries)
        entry = entries.shift
        entry[0, 2].match?(/[RC]/) ? [entry[3..], entries.shift] : [entry[3..]]
      end

      def file_state(path)
        stat = File.lstat(path)
        [stat.ftype, stat.mode, content_of(path, stat: stat)]
      rescue Errno::ENOENT, Errno::ENOTDIR
        nil
      end

      # Where a link points, and what a regular file holds. There is nothing to say about anything else.
      def content_of(path, stat:)
        return File.readlink(path) if stat.symlink?
        Digest::SHA256.file(path).hexdigest if stat.file?
      end
    end
  end
end
