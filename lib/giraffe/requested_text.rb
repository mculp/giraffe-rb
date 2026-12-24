# frozen_string_literal: true

require_relative "errors"

module Giraffe
  # What the ticket wants the pull request's own title or description to show. VERIFY audits a candidate that has neither
  # yet, so it only sees that the change does what they have to describe. Whoever writes them quotes the passage that shows
  # it, and a text without that passage is refused.
  class RequestedText
    # How the audit names its evidence for such a criterion. The note says what the text has to show.
    REF = /\Apull request(?:'s)? (?:text|title|description|body)\b/i

    def initialize(verification)
      @audit = verification.to_h["ac_audit"].to_h
    end

    # For whoever writes the text. Most tickets ask for nothing in it.
    def inputs = notes.empty? ? {} : {"text_has_to_show" => notes}

    def check!(output)
      text = words(output.values_at("title", "body").join("\n"))
      missing = notes.zip(output["quotes"].to_a).reject { |_note, quote| shown?(words(quote), text: text) }.map(&:first)
      return output if missing.empty?
      raise InvalidOutput, "quotes needs a passage from the title or the body, word for word, that shows each of these: #{missing.join('; ')}"
    end

    private

    attr_reader :audit

    def notes
      @notes ||= audit.values_at("clauses", "missed").flatten.compact.flat_map { |row| row["evidence"].to_a }
                      .select { |entry| entry["ref"].match?(REF) }.map { |entry| entry["note"] }
    end

    def shown?(quote, text:) = !quote.empty? && text.include?(quote)

    # Markdown and line breaks make no difference.
    def words(text) = text.to_s.downcase.scan(/[[:alnum:]]+/).join(" ")
  end
end
