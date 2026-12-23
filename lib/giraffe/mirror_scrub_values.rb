# frozen_string_literal: true

require_relative "../../scripts/content_scan"

module Giraffe
  # Recursive secret and host-path scrubbing helpers shared by MirrorScrub and MirrorExtras.
  module MirrorScrubValues
    KEY_MARKER = /PRIVATE KEY(?: BLOCK)?-----/
    BASE64_RUN = %r{[A-Za-z0-9+/]{40,}}

    module_function

    def calls(data)
      entries = data["calls"]
      entries.is_a?(Hash) ? data.merge("calls" => values(entries)) : data
    end

    def progress(data)
      entries = data["workflow_progress"]
      entries.is_a?(Hash) ? data.merge("workflow_progress" => entries.transform_values { |row| progress_record(row) }) : data
    end

    def progress_record(record)
      return record unless record.is_a?(Hash)
      out = record.key?("outputs") ? scrub_inline_outputs(record) : record
      out["history"].is_a?(Array) ? out.merge("history" => out["history"].map { |entry| progress_record(entry) }) : out
    end

    def scrub_inline_outputs(record)
      private_material?(record["outputs"]) ? record.except("outputs") : record.merge("outputs" => tree(record["outputs"]))
    end

    def private_material?(value)
      joined = PrGraph::ContentScan.texts(value).join("\n")
      return true if joined.match?(KEY_MARKER)
      joined.include?("[REDACTED]") && joined.scan(BASE64_RUN).any? { |run| mixed?(run) }
    end

    def mixed?(run) = [/[a-z]/, /[A-Z]/, /\d/].all? { |kind| run.match?(kind) }

    def values(value)
      return value.map { |item| values(item) } if value.is_a?(Array)
      return value.transform_values { |item| values(item) } if value.is_a?(Hash)
      value.is_a?(String) ? text(value) : value
    end

    def tree(value)
      return value.map { |item| tree(item) } if value.is_a?(Array)
      return scrub_hash(value) if value.is_a?(Hash)
      value.is_a?(String) ? text(value) : value
    end

    def scrub_hash(hash)
      seen = {}
      hash.each_with_object({}) { |(key, item), out| out[unique_key(key, seen: seen)] = tree(item) }
    end

    def unique_key(key, seen:)
      base = key.is_a?(String) ? text(key) : key
      return base unless base.is_a?(String)
      candidate = seen.key?(base) ? next_key(base, seen: seen) : base
      seen[candidate] = true
      candidate
    end

    def next_key(base, seen:)
      suffix = 2
      suffix += 1 while seen.key?("#{base} (redacted #{suffix})")
      "#{base} (redacted #{suffix})"
    end

    def text(value)
      return "[REDACTED]" if private_material?(value)
      MirrorScrub.scrub_detail(PrGraph::ContentScan.redact(value.scrub))
    end
  end
end
