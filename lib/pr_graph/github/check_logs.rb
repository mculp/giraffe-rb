# frozen_string_literal: true

require_relative "../content/content_scan"
require_relative "log_excerpt"

module PrGraph
  module GitHub
    # Fetches a bounded, secret-scrubbed failing CI log excerpt for a check run, with graceful fallback to check output.
    class CheckLogs
      MAX_BYTES = 12_000
      TRUNCATED = "... [log truncated] ...\n"
      ACTIONS_RUN = %r{/actions/runs/(\d+)(?:/job/\d+)?}
      CHECK_RUN_ID = /\Acheck-run:(\d+)\z/

      def initialize(transport, max_bytes: MAX_BYTES)
        @transport, @max_bytes = transport, max_bytes
      end

      def fetch(repo:, check:)
        return unless repo && check.is_a?(Hash)
        raw = actions_log(repo: repo, check: check) || api_check_output(repo: repo, check: check) || inline_output(check)
        bound_and_scrub(raw)
      end

      private

      attr_reader :transport, :max_bytes

      def actions_log(repo:, check:)
        run_id = actions_run_id(check)
        return unless run_id
        present(transport.capture("gh", "run", "view", run_id, "--repo", repo, "--log-failed"))
      rescue StandardError
        nil
      end

      def actions_run_id(check)
        url = check["details_url"] ? check["details_url"] : check["html_url"]
        url.to_s[ACTIONS_RUN, 1]
      end

      def api_check_output(repo:, check:)
        id = check["run_id"].to_s[CHECK_RUN_ID, 1]
        return unless id
        format_output(transport.get("repos/#{repo}/check-runs/#{id}")["output"])
      rescue StandardError
        nil
      end

      def inline_output(check)
        format_output(check["output"]) || format_fields(check, keys: %w[title summary description text])
      end

      def format_output(output)
        return present(output) if output.is_a?(String)
        format_fields(output, keys: %w[title summary text]) if output.is_a?(Hash)
      end

      def format_fields(hash, keys:)
        parts = keys.filter_map { |key| present(hash[key]) }
        parts.empty? ? nil : parts.join("\n")
      end

      def bound_and_scrub(raw)
        return unless raw
        redacted = ContentScan.redact(raw.to_s.scrub).strip
        return if redacted.empty?
        return redacted if redacted.bytesize <= max_bytes
        excerpt(redacted) || truncate_tail(redacted)
      end

      def excerpt(text)
        LogExcerpt.build(text, max_bytes: max_bytes, marker: TRUNCATED)
      end

      def truncate_tail(text)
        return text.byteslice(-max_bytes, max_bytes).scrub("") if max_bytes <= TRUNCATED.bytesize
        budget = max_bytes - TRUNCATED.bytesize
        "#{TRUNCATED}#{text.byteslice(-budget, budget).scrub('')}"
      end

      def present(value)
        text = value.to_s.strip
        text.empty? ? nil : text
      end
    end
  end
end
