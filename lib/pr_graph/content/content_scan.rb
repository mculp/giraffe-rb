# frozen_string_literal: true

require "json"

module PrGraph
  module ContentScan
    MAX_BYTES = 1_000_000
    SECRET = Regexp.union(
      /(?:AKIA|ASIA)[0-9A-Z]{16}/, /gh[pousr]_[A-Za-z0-9]{36,}/, /github_pat_\w{22,}/, /xox[abposr]-[A-Za-z0-9-]{10,}/,
      /sk-ant-[\w-]{20,}/, /[sr]k_live_[A-Za-z0-9]{16,}/, /lin_api_[A-Za-z0-9]{32,}/, /bkua_[A-Za-z0-9]{32,}/,
      /AIza[\w-]{35}/, /-----BEGIN [A-Z ]*PRIVATE KEY-----/
    )
    Document = Data.define(:content, :json)

    module_function

    # Existing callers supply the document and its serialization as separate arguments.
    def violation(*document) = scan(Document.new(*document))

    def redact(text) = text.gsub(SECRET, "[REDACTED]")

    # Flattens a JSON-like value into unescaped strings so secrets cannot hide behind JSON escapes when scanned.
    def texts(value)
      case value
      when Hash then value.flat_map { |key, inner| [key.to_s, *texts(inner)] }
      when Array then value.flat_map { |inner| texts(inner) }
      else [value.to_s]
      end
    end

    def scan(document)
      return "it is larger than #{MAX_BYTES / 1_000_000} MB" if document.json.bytesize > MAX_BYTES
      "it matches a secret pattern" if texts(document.content).any? { |text| text.match?(SECRET) }
    end
    private_class_method :scan
  end
end
