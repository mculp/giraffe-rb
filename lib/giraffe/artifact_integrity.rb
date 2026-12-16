# frozen_string_literal: true

require "digest"
require "json"
require_relative "local_store"

module Giraffe
  # Compares each artifact's stored bytes with the SHA-256 and size its run recorded.
  # Tampered bytes report "mismatch", deleted blobs report "missing", and uncopied binary blobs on a restored run
  # report "unavailable". Nothing missing or altered is ever presented as valid.
  class ArtifactIntegrity
    def initialize(run)
      @run = run
    end

    # A verdict per artifact ID for the run's artifacts.
    def verify(artifacts)
      rows = recorded
      artifacts.to_h { |item| [item["artifact_id"], verdict(item: item, row: rows[item["artifact_id"]])] }
    end

    def missing(attempt_id = nil) = {"state" => "missing", "run_id" => run.id, "attempt_id" => attempt_id}

    private

    attr_reader :run

    def recorded
      path = LocalStore.sibling(run.store.path, ".artifacts.jsonl")
      return {} unless File.file?(path)
      File.readlines(path).filter_map { |line| JSON.parse(line) rescue nil }
        .select { |row| row.is_a?(Hash) && row["e"] == "artifact" }.to_h { |row| [row["artifact_id"], row] }
    end

    def verdict(item:, row:)
      result = {"state" => "mismatch", "run_id" => run.id, "attempt_id" => item["attempt_id"]}
      return result unless recorded?(item: item, row: row)
      compare(result: result, file: blob(row), row: row)
    rescue SystemCallError
      result.merge("state" => "missing")
    end

    def recorded?(item:, row:) = row && item["content_sha256"] && row["content_sha256"] == item["content_sha256"]

    def compare(result:, file:, row:)
      return result unless file
      return result.merge("state" => absent(row)) unless File.file?(file)
      actual = Digest::SHA256.file(file).hexdigest
      matches?(file: file, actual: actual, row: row) ? result.merge("state" => "verified") : result.merge("actual_sha256" => actual)
    end

    def matches?(file:, actual:, row:)
      actual == row["content_sha256"] && File.size(file) == row["content_bytes"]
    end

    # Binary content that stays on the original machine (e.g. screenshots) is reported as unavailable on a restored run.
    # Missing text/JSON blobs (or any missing blob on a local run) are reported as missing.
    def absent(row)
      return "unavailable" if inspected? && binary?(row["content_type"])
      "missing"
    end

    def inspected? = File.file?(LocalStore.sibling(run.path, ".inspected.json"))

    def binary?(type) = !type.to_s.empty? && type != "application/json" && !type.start_with?("text/")

    # The artifact's file path, only when it lies inside the run's directory.
    def blob(row)
      root = File.expand_path(run.directory)
      file = File.expand_path(row.fetch("content_ref", ""), root)
      file if file.start_with?(root + File::SEPARATOR)
    end
  end
end
