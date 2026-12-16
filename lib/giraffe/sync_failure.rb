# frozen_string_literal: true

require_relative "../../scripts/content_scan"

module Giraffe
  # Turns a failed sync into a structured, credential-free {error, code} pair for .sync.json and the panel.
  module SyncFailure
    CODES = %w[missing_context access_denied incomplete_sync].freeze
    REDACTED = "[REDACTED]"

    DENIED = /denied|forbidden|unauthori[sz]ed|not authori[sz]ed|permissions?\s+(denied|required|error)|insufficient permission|not logged in|login required|sign.?in required|\b(http|status|code)[\s:=]*40[13]\b|\b40[13]\s+(forbidden|unauthori[sz]ed)/i
    MISSING = /(context[^\n]{0,80}(not found|does not exist|doesn't exist|unknown|no such|missing))|(no such|unknown|missing)\s+context|\b404\b[^\n]{0,80}context/i

    REDACTIONS = [
      [/(authorization|proxy-authorization|x-api-key|cookie|set-cookie)\s*[:=]\s*[^\r\n]*/i, "\\1: #{REDACTED}"],
      [/\bbearer\s+[A-Za-z0-9._~+\/=-]+/i, "Bearer #{REDACTED}"],
      [/\bbasic\s+[A-Za-z0-9+\/=]{8,}/i, "Basic #{REDACTED}"],
      [/([A-Za-z0-9_.-]*(?:token|secret|password|passwd|credential|api[_-]?key|access[_-]?key|private[_-]?key)[A-Za-z0-9_.-]*)(\s*[:=]\s*)("[^"]*"|'[^']*'|\S+)/i, "\\1\\2#{REDACTED}"],
      [/\b(?:gh[pousr]_|github_pat_|sk-|xox[abprs]-|AKIA|glpat-)[A-Za-z0-9_-]{8,}/, REDACTED],
      [/\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]*/, REDACTED],
      [%r{(\w+://)[^/\s:@]+:[^/\s@]+@}, "\\1#{REDACTED}@"]
    ].freeze

    module_function

    def redact(text)
      cleaned = REDACTIONS.reduce(text.to_s) { |memo, (pattern, replacement)| memo.gsub(pattern, replacement) }
      PrGraph::ContentScan.redact(cleaned)
    end

    def classify(text)
      text = text.to_s
      return "access_denied" if text.match?(DENIED)
      return "missing_context" if text.match?(MISSING)
      "incomplete_sync"
    end

    # The fields .sync.json records for a failure.
    def describe(error)
      code = error.respond_to?(:code) && CODES.include?(error.code) ? error.code : classify(error.message)
      {"error" => redact(error.message), "code" => code}
    end
  end
end
