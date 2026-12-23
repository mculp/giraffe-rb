# frozen_string_literal: true

require_relative "../run"
require_relative "../state_delta"
require_relative "row_summary"
require_relative "../runs/hierarchy"

module Giraffe
  class Observer
    # Only directories immediately below the operator's configured root are
    # candidates. Restores can have arbitrary directory names. Never interpolate
    # a client's choice into a path, and never load a backend from a journal.
    class Catalog
      # A run's own fields, and the children a project still has to count against every other run.
      Entry = Data.define(:row, :children)
      private_constant :Entry

      attr_reader :skipped

      def initialize(directory)
        @root = File.expand_path(directory)
        @skipped = 0
        @paths = {}
      end

      def rows
        return [] unless File.directory?(root)
        @rows ||= entries.map { |entry| rolled_up(entry) }
                         .sort_by { |row| [row["created_at"], row["run_id"]] }.reverse
      end

      def row_for(run) = rolled_up(entry(run.state, directory: run.directory))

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

      def entries = @entries ||= candidates.filter_map { |dir| summary(dir) }

      def rolled_up(entry)
        return entry.row unless entry.children
        entry.row.merge("children_total" => entry.children.size, "children_delivered" => Runs::Hierarchy.delivered(entry.children, ids: delivered_ids))
      end

      # Two directories that claim one ID leave its path nil. Neither copy can be opened, so neither counts.
      def delivered_ids = @delivered_ids ||= Runs::Hierarchy.delivered_ids(entries.map(&:row)).select { |id| paths[id] }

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
          latest_from(file)
        end
      end

      def latest_from(file)
        record = JSON.parse(tail(file, size: 8192))
        return record unless StateDelta.delta?(record)
        file.rewind
        StateJournal.new.read(file).last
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
        found = entry(state, directory: dir)
        paths[id] = paths.key?(id) ? nil : File.join(dir, "run.jsonl")
        found
      end

      def entry(state, directory:)
        row = metadata(state, directory: directory)
        summary = RowSummary.new(Run.new(File.join(directory, "run.jsonl"), store: nil, state: state))
        Entry.new(row: row.merge(summary.fields), children: summary.children)
      end

      def metadata(state, directory:)
        ticket = state.fetch("ticket").slice("id", "title")
        fields = [ticket["id"], ticket["title"], state["created_at"], state["status"]]
        raise Error unless fields.all?(String) && state["revision"].is_a?(Integer)
        restored = Run.inspected?(File.join(directory, "run.jsonl")) ? {"restored" => true} : {}
        state.slice("run_id", "created_at", "status", "revision", "kind").compact.merge("ticket" => ticket, **restored, **parent(state))
      end

      def parent(state) = {"parent_run_id" => Runs::Hierarchy.parent_id(state)}.compact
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
