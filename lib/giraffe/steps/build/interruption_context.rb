# frozen_string_literal: true

require_relative "../../../../scripts/content_scan"
require_relative "../../errors"
require_relative "../../mirror_scrub"

module Giraffe
  module Steps
    class Build
      # Builds bounded, redacted recovery context for interrupted BUILD retries and extracts
      # timeout metadata from CommandLimit errors without leaking secrets or bloating prompts.
      module InterruptionContext
        MAX_PATHS = 20
        MAX_DETAIL_BYTES = 500
        TIMEOUT_SECONDS_PATTERN = /timed out after (\d+(?:\.\d+)?)s\b/
        TIMEOUT_GUIDANCE = "Previous BUILD attempt timed out. Continue from the preserved workspace edits; " \
                           "avoid slow unbounded full-suite commands and prefer repo_checks.changed_test_command " \
                           "or targeted spec_command runs for the files you changed."

        module_function

        def metadata(error)
          return {} unless error.is_a?(CommandLimit)
          detail = sanitize_detail(error.message)
          {"detail" => detail.empty? ? nil : detail, "timeout_seconds" => extract_timeout_seconds(detail)}.compact
        end

        def build(entry)
          base = {"reason" => entry["reason"], "modified_paths" => bounded_paths(entry["modified"]),
                  "untracked_paths" => bounded_paths(entry["untracked"])}.merge(truncation_counts(entry))
          entry["reason"] == "timeout" ? base.merge(timeout_fields(entry)) : base
        end

        def sanitize_detail(text)
          cleaned = MirrorScrub.scrub_detail(PrGraph::ContentScan.redact(text.to_s.scrub).strip)
          return cleaned if cleaned.bytesize <= MAX_DETAIL_BYTES
          cleaned.byteslice(0, MAX_DETAIL_BYTES).scrub("")
        end

        def extract_timeout_seconds(detail)
          match = TIMEOUT_SECONDS_PATTERN.match(detail)
          return nil unless match
          raw = match[1]
          raw.include?(".") ? raw.to_f : raw.to_i
        end

        def bounded_paths(paths)
          Array(paths).first(MAX_PATHS).map { |path| PrGraph::ContentScan.redact(path.to_s.scrub) }
        end

        def truncation_counts(entry)
          modified, untracked = Array(entry["modified"]).size, Array(entry["untracked"]).size
          {"total_modified_paths" => (modified if modified > MAX_PATHS),
           "total_untracked_paths" => (untracked if untracked > MAX_PATHS)}.compact
        end

        def timeout_fields(entry)
          detail = sanitize_detail(entry["detail"])
          seconds = entry["timeout_seconds"].nil? ? extract_timeout_seconds(detail) : entry["timeout_seconds"]
          guidance = TIMEOUT_GUIDANCE if seconds
          {"guidance" => guidance, "detail" => detail.empty? ? nil : detail, "timeout_seconds" => seconds}.compact
        end

        private_class_method :extract_timeout_seconds, :bounded_paths, :truncation_counts, :timeout_fields
      end
    end
  end
end
