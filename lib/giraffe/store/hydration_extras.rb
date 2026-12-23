# frozen_string_literal: true

require "digest"
require "json"

module PrGraph
  # Reads and integrity-checks stored tool_outputs/*.json blobs and run.calls.jsonl rows
  # on hydrate, staying backwards compatible with checkpoints that predate both kinds.
  class HydrationExtras
    def self.canonical(value)
      case value
      when Hash then value.sort.to_h { |key, item| [key, canonical(item)] }
      when Array then value.map { |item| canonical(item) }
      else value
      end
    end

    def self.canonical_digest(value) = Digest::SHA256.hexdigest(JSON.generate(canonical(value)))

    def initialize(records)
      @records = records
    end

    def read(checkpoint)
      [tool_outputs(checkpoint), calls(checkpoint)]
    end

    private

    attr_reader :records

    def tool_outputs(checkpoint)
      expected = checkpoint&.fetch("tool_outputs", nil)
      return {} if checkpoint && expected.nil?
      held = collect_outputs(records.contents(Store::TOOL_OUTPUT))
      expected ? verify_outputs(held, expected: expected) : held
    end

    def collect_outputs(rows)
      rows.each_with_object({}) { |row, result| collect_output(row, into: result) }
    end

    def collect_output(row, into:)
      name = validate_output_name!(row.fetch("name"))
      text = verified_output_text(name, text: row.fetch("text"), sha: row.fetch("sha256"))
      raise Store::Error, "#{Store::TOOL_OUTPUT} holds two different outputs named #{name}" if into.key?(name) && into[name] != text
      into[name] = text
    end

    def verified_output_text(name, text:, sha:)
      raise Store::Error, "tool output #{name} failed integrity check" unless Digest::SHA256.hexdigest(text) == sha
      text
    end

    def verify_outputs(held, expected:)
      expected.each_key { |name| validate_output_name!(name) }
      selected = held.slice(*expected.keys)
      actual = selected.transform_values { |text| Digest::SHA256.hexdigest(text) }
      raise Store::Error, "synced tool outputs are missing or changed" unless actual == expected
      selected
    end

    def validate_output_name!(name)
      return name if name.is_a?(String) && name.match?(Store::TOOL_OUTPUT_NAME)
      raise Store::Error, "#{Store::TOOL_OUTPUT} holds a tool output with an unusable name: #{name.inspect}"
    end

    def calls(checkpoint)
      expected = checkpoint&.fetch("calls", nil)
      return [] if checkpoint && expected.nil?
      entries = collect_calls(records.contents(Store::CALL_LOG))
      expected ? verify_calls(entries, expected: expected) : entries
    end

    def collect_calls(rows)
      grouped = rows.group_by { |row| row.fetch("seq") }
      seqs = grouped.keys.sort
      check_sequence!(seqs)
      seqs.map { |seq| unique_call(grouped.fetch(seq), seq: seq) }
    end

    def check_sequence!(seqs)
      return if seqs.empty? || seqs == (1..seqs.length).to_a
      raise Store::Error, "#{Store::CALL_LOG} has a sequence gap or invalid sequence number"
    end

    def unique_call(rows, seq:)
      entry, digest = rows.first.fetch("entry"), rows.first.fetch("digest")
      raise Store::Error, "#{Store::CALL_LOG} holds conflicting rows for sequence #{seq}" unless rows_match?(rows, entry: entry, digest: digest)
      raise Store::Error, "#{Store::CALL_LOG} row #{seq} failed integrity check" unless self.class.canonical_digest(entry) == digest
      entry
    end

    def rows_match?(rows, entry:, digest:)
      canonical = self.class.canonical(entry)
      rows.all? { |row| row.fetch("digest") == digest && self.class.canonical(row.fetch("entry")) == canonical }
    end

    def verify_calls(entries, expected:)
      count, digest = expected.fetch("count"), expected.fetch("sha256")
      raise Store::Error, "synced #{Store::CALL_LOG} rows are missing" if entries.length < count
      selected = entries.first(count)
      raise Store::Error, "synced #{Store::CALL_LOG} digest mismatch" unless self.class.canonical_digest(selected) == digest
      selected
    end
  end
end
