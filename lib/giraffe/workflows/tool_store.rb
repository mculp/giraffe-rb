# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "tmpdir"
require_relative "../errors"

module Giraffe
  module Workflows
    # Keeps full tool outputs in a per-attempt file under the run directory and leaves only bounded
    # summaries and digests in the state journal, so large reports never overflow .state.jsonl.
    module ToolStore
      class StorageError < Error; end

      MAX_INLINE_BYTES = 16_384
      MAX_ARG_BYTES = 32_768
      MAX_HISTORY = 10
      MAX_COUNTS = 50
      MAX_REGRESSED = 20
      MAX_EXCERPT_BYTES = 2_000
      HISTORY_STRIP = %w[outputs evidence selection resolved_inputs].freeze

      def self.store(directory, attempt_id:, outputs:)
        json = JSON.generate(outputs)
        sha = Digest::SHA256.hexdigest(json)
        ref = write_blob(directory, attempt_id: attempt_id, json: json)
        inline = json.bytesize <= MAX_INLINE_BYTES ? {"outputs" => outputs} : {}
        inline.merge("outputs_ref" => ref, "outputs_sha256" => sha).compact
      end

      def self.read(directory, record:)
        return nil unless record.is_a?(Hash)
        return record["outputs"] if record.key?("outputs")
        read_blob(directory, ref: record["outputs_ref"], expected_sha: record["outputs_sha256"])
      end

      def self.compact_evidence(outputs)
        counts = outputs["counts"].is_a?(Hash) ? outputs["counts"].first(MAX_COUNTS).to_h : {}
        regressed = Array(outputs["regressed"]).grep(String).first(MAX_REGRESSED)
        excerpt = outputs["excerpt"].to_s.byteslice(0, MAX_EXCERPT_BYTES).to_s.scrub("")
        {"counts" => counts, "regressed" => regressed, "excerpt" => excerpt}
      end

      def self.compact_history(history)
        Array(history).last(MAX_HISTORY).map { |row| row.is_a?(Hash) ? row.except(*HISTORY_STRIP) : row }
      end

      # Small inputs travel inline as --<name>=<value>; larger values go in a temp file as --<name>-file=<path>.
      def self.with_input_args(inputs)
        Dir.mktmpdir("giraffe-tool-inputs-") { |dir| yield inputs.map { |name, value| encode_arg(dir, name: name, value: value) } }
      end

      def self.encode_arg(dir, name:, value:)
        raw = value.is_a?(String) ? value : JSON.generate(value)
        return "--#{name}=#{raw}" if raw.bytesize <= MAX_ARG_BYTES
        path = File.join(dir, "#{name}.json")
        File.write(path, raw, mode: "wb", perm: 0o400)
        "--#{name}-file=#{path}"
      end

      def self.write_blob(directory, attempt_id:, json:)
        return nil unless directory && File.directory?(directory)
        File.join("tool_outputs", "#{attempt_id}.json").tap { |rel| persist(File.join(directory, rel), json: json) }
      rescue SystemCallError => error
        raise StorageError, "tool output could not be retained: #{error.message}"
      end

      def self.persist(path, json:)
        FileUtils.mkdir_p(File.dirname(path), mode: 0o700)
        tmp = "#{path}.tmp-#{Process.pid}-#{Thread.current.object_id}"
        File.write(tmp, json, mode: "wb", perm: 0o600)
        File.rename(tmp, path)
      end

      def self.read_blob(directory, ref:, expected_sha:)
        return nil unless directory && ref.is_a?(String) && expected_sha.is_a?(String)
        raw = File.binread(File.join(directory, ref))
        Digest::SHA256.hexdigest(raw) == expected_sha ? JSON.parse(raw) : nil
      rescue SystemCallError, JSON::ParserError
        nil
      end
    end
  end
end
