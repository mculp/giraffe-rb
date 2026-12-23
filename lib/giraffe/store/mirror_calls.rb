# frozen_string_literal: true

require "json"
require_relative "../errors"
require_relative "../mirror_scrub"
require_relative "../store"

module Giraffe
  # Mirrors CallLedger sibling logs (run.calls.jsonl) idempotently with canonical SHA-256 checks.
  class MirrorCalls
    CALL_LOG = PrGraph::Shapes::CALL_LOG

    def initialize(store, mirror:)
      @store = store
      @mirror = mirror
    end

    def publish
      return nil unless supported?
      rows = read_rows
      return nil if rows.empty?
      sync_rows(rows, held: mirror.read_records(CALL_LOG))
      {"count" => rows.length, "sha256" => MirrorExtras.canonical_digest(rows)}
    end

    private

    attr_reader :store, :mirror

    def supported? = mirror.respond_to?(:supports_kind?) ? mirror.supports_kind?(CALL_LOG) : true

    def sync_rows(rows, held:)
      verify_prefix!(rows, held: held)
      commit_missing(rows, held: held)
    end

    def read_rows
      path = safe_file(File.dirname(store.path), name: File.basename(RunFiles.new(store.path, ".calls.jsonl").path))
      return [] unless path
      File.readlines(path, encoding: Encoding::UTF_8).filter_map { |line| parse_line(line) }
    end

    def safe_file(dir, name:)
      return nil unless File.directory?(dir) && !File.symlink?(dir)
      path = File.join(dir, name)
      return nil unless File.file?(path) && !File.symlink?(path)
      path if File.realpath(path) == File.join(File.realpath(dir), name)
    end

    def parse_line(line)
      return nil if line.strip.empty?
      row = JSON.parse(line)
      row.is_a?(Hash) ? MirrorScrubValues.values(row) : raise(Error, "call log contains an invalid row")
    rescue JSON::ParserError
      raise Error, "call log contains an invalid row"
    end

    def verify_prefix!(rows, held:)
      held.each { |record| verify_record!(record, rows: rows) }
    end

    def verify_record!(record, rows:)
      seq = record.fetch("seq")
      expected = seq.is_a?(Integer) && seq >= 1 ? rows[seq - 1] : nil
      ok = expected && same_call?(record, expected: expected)
      raise Error, "#{mirror.destination} history diverges from this local run" unless ok
    end

    def same_call?(record, expected:)
      record["digest"] == MirrorExtras.canonical_digest(expected) &&
        MirrorExtras.canonical(record["entry"]) == MirrorExtras.canonical(expected)
    end

    def commit_missing(rows, held:)
      present = held.to_h { |record| [record.fetch("seq"), true] }
      rows.each_with_index do |entry, index|
        mirror.commit_call(index + 1, digest: MirrorExtras.canonical_digest(entry), entry: entry) unless present[index + 1]
      end
    end
  end
end
