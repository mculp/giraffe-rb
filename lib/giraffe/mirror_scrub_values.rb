# frozen_string_literal: true

require_relative "../../scripts/content_scan"

module Giraffe
  # Recursive secret and host-path scrubbing helpers shared by MirrorScrub and MirrorExtras.
  module MirrorScrubValues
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
      out = record.key?("outputs") ? record.merge("outputs" => tree(record["outputs"])) : record
      out["history"].is_a?(Array) ? out.merge("history" => out["history"].map { |entry| progress_record(entry) }) : out
    end

    def values(value)
      return value.map { |item| values(item) } if value.is_a?(Array)
      return value.transform_values { |item| values(item) } if value.is_a?(Hash)
      value.is_a?(String) ? text(value) : value
    end

    def tree(value)
      return value.map { |item| tree(item) } if value.is_a?(Array)
      return value.to_h { |key, item| [key.is_a?(String) ? text(key) : key, tree(item)] } if value.is_a?(Hash)
      value.is_a?(String) ? text(value) : value
    end

    def text(value) = MirrorScrub.scrub_detail(PrGraph::ContentScan.redact(value.scrub))
  end
end
