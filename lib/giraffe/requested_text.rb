# frozen_string_literal: true

require_relative "errors"

module Giraffe
  # What the ticket wants the pull request's own title or description to show. VERIFY audits a candidate that has neither
  # yet, so it only sees that the change does what they have to describe. Whoever writes them quotes the passage that shows
  # it, and a text without that passage is refused.
  class RequestedText
    # How the audit names its evidence for such a criterion, and the part of the text that means. The note says what that
    # part has to show.
    REF = /\A(?:pull request|PR)(?:'s)? (title|description|body|text)\b/i
    PARTS = {"title" => "title", "description" => "body", "body" => "body", "text" => "title or body"}.freeze

    def initialize(verification)
      @audit = verification.to_h["ac_audit"].to_h
    end

    # For whoever writes the text. Most tickets ask for nothing in it.
    def inputs = wanted.empty? ? {} : {"text_has_to_show" => wanted}

    def check!(output)
      missing = wanted.zip(output["quotes"].to_a).reject { |entry, quote| shown?(plain(quote), text: plain(output.values_at(*entry["in"].split(" or ")).join("\n"))) }
      return output if missing.empty?
      raise InvalidOutput, "quotes needs an exact passage that shows #{missing.map { |entry, _quote| "in the #{entry['in']}: #{entry['what']}" }.join('; ')}"
    end

    private

    attr_reader :audit

    def wanted
      @wanted ||= audit.values_at("clauses", "missed").flatten.compact.flat_map { |row| row["evidence"].to_a }.filter_map do |entry|
        part = entry["ref"][REF, 1]
        {"in" => PARTS.fetch(part.downcase), "what" => entry["note"]} if part
      end
    end

    def shown?(quote, text:) = !quote.empty? && text.include?(quote)

    # Backticks, stars and line breaks make no difference. Any other character can be part of a command.
    def plain(text) = text.to_s.delete("`*").split.join(" ")
  end
end
