# frozen_string_literal: true

require_relative "../run"

module Giraffe
  class Observer
    # Only directories immediately below the operator's configured root are
    # candidates. Restores can have arbitrary directory names. Never interpolate
    # a client's choice into a path, and never load a backend from a journal.
    class Catalog
      attr_reader :skipped

      def initialize(directory)
        @root = File.expand_path(directory)
        @skipped = 0
        @paths = {}
      end

      def rows
        return [] unless File.directory?(root)
        @rows ||= candidates.filter_map { |dir| summary(dir) }
                     .sort_by { |row| [row["created_at"], row["run_id"]] }.reverse
      end

      def open(id)
        path = paths.fetch(id) { raise Error, "run not found in this directory" }
        raise Error, "ambiguous run ID in this directory" unless path
        check_files(File.dirname(path))
        state = RunState.latest(LocalStore.read_states(path), id: id)
        Run.new(path, store: LocalStore.new(path: path, run_id: id), state: state)
      end

      private

      attr_reader :root, :paths
      attr_writer :skipped

      def summary(dir)
        return if File.symlink?(dir) || !File.directory?(dir)
        register(dir, state: last_record(File.join(dir, "run.state.jsonl"))) if journals?(dir)
      rescue JSON::ParserError, SystemCallError, Error, KeyError, TypeError, NoMethodError
        self.skipped = skipped + 1
        nil
      end

      # History can hold many full checkpoints. Only the selected run needs
      # replay. An append and the tail read share the journal's lock.
      def last_record(path)
        File.open(path, "rb") do |file|
          file.flock(File::LOCK_SH)
          JSON.parse(tail(file, size: 8192))
        end
      end

      def tail(file, size:)
        limit = [file.size, PrGraph::ContentScan::MAX_BYTES + 1].min
        file.seek(-[size, limit].min, IO::SEEK_END)
        lines = file.read.lines
        return lines.last if lines.size > 1 || size >= limit
        tail(file, size: size * 4)
      end

      def candidates
        top = Dir.children(root).map { |name| File.join(root, name) }
        restored = File.join(root, "restored")
        return top unless File.directory?(restored) && !File.symlink?(restored)
        top + Dir.children(restored).map { |name| File.join(restored, name) }
      end

      def register(dir, state:)
        id = state.fetch("run_id")
        raise Error unless id.is_a?(String) && id.match?(PrGraph::EventLog::UUID) && state["version"] == 1
        row = metadata(state, directory: dir)
        paths[id] = paths.key?(id) ? nil : File.join(dir, "run.jsonl")
        row
      end

      def metadata(state, directory:)
        ticket = state.fetch("ticket").slice("id", "title")
        fields = [ticket["id"], ticket["title"], state["created_at"], state["status"]]
        raise Error unless fields.all?(String) && state["revision"].is_a?(Integer)
        restored = Run.inspected?(File.join(directory, "run.jsonl")) ? {"restored" => true} : {}
        state.slice("run_id", "created_at", "status", "revision", "kind", "parent_run_id").compact.merge("ticket" => ticket, **restored)
      end

      def journals?(dir) = %w[run.state.jsonl run.jsonl].all? { |name| regular?(File.join(dir, name)) }
      def regular?(file) = !File.symlink?(file) && File.file?(file)

      def check_files(dir)
        Dir.children(dir).grep(/\A(?:run\.|harness\.lock\z|cancel\.request\z)/).each do |name|
          file = File.join(dir, name)
          %w[run.coordinator run.artifacts].include?(name) ? check_directory(file) : check_file(file)
        end
      end

      def check_directory(dir)
        raise Error, "unsafe run directory" if File.symlink?(dir) || !File.directory?(dir)
        Dir.each_child(dir) { |name| check_file(File.join(dir, name)) }
      end

      def check_file(file)
        raise Error, "unsafe run file" unless File.lstat(file).file?
      rescue Errno::ENOENT
        nil
      end
    end
  end
end
