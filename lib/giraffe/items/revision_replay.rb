# frozen_string_literal: true

require "fileutils"
require "json"
require "tmpdir"
require_relative "../observer"
require_relative "../control/run_commands"

module Giraffe
  module Items
    SnapshotSource = Data.define(:snapshot, :real_run_dir, :artifact_reader, :actions)

    # Reads a run snapshot either live or at an exact historical state revision without mutating the run.
    class RevisionReplay
      def initialize(runs_dir, config: nil)
        @runs_dir, @config = File.expand_path(runs_dir), config
      end

      def open(run_id, at_revision: nil, &block)
        real_run = load_run(run_id)
        return live(run_id, real_run_dir: File.dirname(real_run.path), &block) unless at_revision
        replay(real_run, at_revision: validate_revision!(at_revision), &block)
      end

      private

      attr_reader :runs_dir, :config

      def load_run(run_id)
        catalog = Observer::Catalog.new(runs_dir)
        catalog.rows
        catalog.open(run_id)
      end

      def validate_revision!(revision)
        return revision if revision.is_a?(Integer) && revision.positive?
        raise Error, "at-revision must be a positive integer"
      end

      def live(run_id, real_run_dir:)
        actions = nil
        snap = Observer.new(runs_dir).read(run_id) { |run, data| actions = actions_for(run, data: data) }.fetch("run")
        yield SnapshotSource.new(snapshot: snap, real_run_dir: real_run_dir, artifact_reader: Observer::Artifact.new(runs_dir), actions: actions)
      end

      def actions_for(run, data:)
        config ? Control::RunCommands.new(config).available(run, snapshot: data) : nil
      end

      def replay(real_run, at_revision:, &block)
        rows = LocalStore.read_states(real_run.path)
        latest = rows.map { |row| row.fetch("revision") }.max
        raise Error, "revision #{at_revision} exceeds run revision #{latest}" if at_revision > latest
        return live(real_run.id, real_run_dir: File.dirname(real_run.path), &block) if at_revision == latest
        with_prefix(real_run, rows: rows.select { |row| row.fetch("revision") <= at_revision }, &block)
      end

      def with_prefix(real_run, rows:)
        Dir.mktmpdir("giraffe-items-replay-") do |tmp|
          ReplayDir.new(real_run, target: File.join(tmp, real_run.id), rows: rows).build
          snap = Observer.new(tmp).read(real_run.id).fetch("run")
          yield SnapshotSource.new(snapshot: snap, real_run_dir: File.dirname(real_run.path), artifact_reader: Observer::Artifact.new(tmp), actions: nil)
        end
      end
    end

    # Materializes a read-only point-in-time prefix of a run directory inside a temp root.
    class ReplayDir
      def initialize(real_run, target:, rows:)
        @source_dir, @target, @rows = File.dirname(real_run.path), target, rows
      end

      def build
        FileUtils.mkdir_p(target, mode: 0o700)
        events = prefix_events
        attempts = events.filter_map { |row| row["attempt_id"] }.uniq
        write_journals(events: events, attempts: attempts)
        copy_support_dirs(attempts: attempts)
      end

      private

      attr_reader :source_dir, :target, :rows

      def write_journals(events:, attempts:)
        write_lines("run.state.jsonl", items: rows)
        write_lines("run.jsonl", items: events)
        copy_filtered("run.artifacts.jsonl", attempts: attempts)
        copy_filtered("run.failures.jsonl", attempts: attempts)
      end

      def prefix_events
        all = read_jsonl(File.join(source_dir, "run.jsonl"))
        known = known_attempts
        stop = all.index { |row| row["e"] == "node" && row["phase"] == "start" && !known.include?(row["attempt_id"]) }
        stop ? all.first(stop) : all
      end

      def known_attempts
        runtime = rows.last.fetch("runtime", {})
        ids = runtime.fetch("attempt_provenance", {}).keys
        ids + workflow_attempts(runtime.fetch("workflow_progress", {}))
      end

      def workflow_attempts(progress)
        progress.values.flat_map { |entry| [entry["attempt_id"]] + Array(entry["history"]).map { |h| h["attempt_id"] } }.compact
      end

      def copy_filtered(name, attempts:)
        path = File.join(source_dir, name)
        return unless File.file?(path)
        write_lines(name, items: prefix_rows(read_jsonl(path), attempts: attempts))
      end

      def prefix_rows(list, attempts:)
        seen = {}
        list.take_while { |row| keep_prefix_row?(row, attempts: attempts, seen: seen) }
      end

      def keep_prefix_row?(row, attempts:, seen:)
        return false unless row_in_prefix?(row, attempts: attempts, seen: seen)
        seen[row["artifact_id"]] = true if row["artifact_id"]
        true
      end

      def row_in_prefix?(row, attempts:, seen:)
        return false if row["attempt_id"] && !attempts.include?(row["attempt_id"])
        row["from_artifact_id"].nil? || seen.key?(row["from_artifact_id"])
      end

      def copy_support_dirs(attempts:)
        copy_manifests(attempts: attempts)
        copy_blobs
      end

      def copy_manifests(attempts:)
        src = File.join(source_dir, "run.coordinator")
        return unless File.directory?(src)
        dst = FileUtils.mkdir_p(File.join(target, "run.coordinator"), mode: 0o700).first
        Dir.children(src).each { |f| copy_manifest(src: src, dst: dst, file: f, attempts: attempts) }
      end

      def copy_manifest(src:, dst:, file:, attempts:)
        path = File.join(src, file)
        return unless File.file?(path) && manifest_included?(path, attempts: attempts)
        FileUtils.cp(path, File.join(dst, file))
      end

      def manifest_included?(path, attempts:)
        data = JSON.parse(File.read(path, encoding: Encoding::UTF_8))
        data["attempt_id"].nil? || attempts.include?(data["attempt_id"])
      rescue JSON::ParserError
        true
      end

      def copy_blobs
        src = File.join(source_dir, "run.artifacts")
        return unless File.directory?(src)
        dst = FileUtils.mkdir_p(File.join(target, "run.artifacts"), mode: 0o700).first
        kept_artifact_ids.each { |id| copy_blob(src: src, dst: dst, id: id) }
      end

      def copy_blob(src:, dst:, id:)
        blob = File.join(src, "#{id}.blob")
        FileUtils.cp(blob, File.join(dst, "#{id}.blob")) if File.file?(blob)
      end

      def kept_artifact_ids
        path = File.join(target, "run.artifacts.jsonl")
        File.file?(path) ? read_jsonl(path).filter_map { |row| row["artifact_id"] }.uniq : []
      end

      def read_jsonl(path)
        File.readlines(path, encoding: Encoding::UTF_8).filter_map { |line| JSON.parse(line) unless line.strip.empty? }
      end

      def write_lines(name, items:)
        File.write(File.join(target, name), items.map { |row| "#{JSON.generate(row)}\n" }.join, mode: "w", perm: 0o600)
      end
    end
  end
end
