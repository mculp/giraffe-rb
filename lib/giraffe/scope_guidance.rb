# frozen_string_literal: true

module Giraffe
  # Which IDs a scope directive may name: the TRIAGE brief's outcome clauses, never its declared gaps. A question that
  # suggests a directive `giraffe answer` would refuse is corrected before a person reads it.
  class ScopeGuidance
    ID = %r{[A-Za-z0-9](?:[A-Za-z0-9._:/-]*[A-Za-z0-9])?}
    COMMAND = /scope (?:waive|choose) /
    # The rest of a directive, up to another one on the same line.
    REST = /(?:(?!`?#{COMMAND})[^`\n])*/
    # A directive in backticks, at the start of a line (or list item), or inside a sentence.
    QUOTED = /`#{COMMAND}(?<id>#{ID})(?<detail>#{REST})`/
    LEADING = /^(?<lead>[ \t]*(?:[-*]|\d+[.)])?[ \t]*)#{COMMAND}(?<id>#{ID})(?<detail>#{REST})/
    INLINE = /\b#{COMMAND}(?<id>#{ID})(?<detail> -- (?!`?#{COMMAND})\S+)?/
    DIRECTIVE = /#{QUOTED}|#{LEADING}|#{INLINE}/
    # Words that follow a mention of the syntax in a sentence. Any other word is taken for the ID someone would copy.
    PROSE = %w[
      a an and answer answers any are as at because but by can command commands directive directives does example for form format here if in instead is
      it line lines may nor not of on option options or ruling rulings should syntax than that the then this to too was when will with would
    ].freeze
    # "The scope choose format" is about the syntax; "reply scope choose copy" is an answer to copy.
    NAMED = /\b(?:a|(?i:the|an|this|that|these|those|each|every|either|any|which|your|its)) \z/
    # No English word after the syntax looks like this.
    ID_SHAPED = /[A-Z0-9:_]/
    # The syntax itself, as the prompt and the documentation write it.
    PLACEHOLDERS = %w[CLAUSE CLAUSE_ID ID].freeze

    def self.for_request(role, inputs:)
      register = inputs.dig("triage", "outcome_register") if role == "investigate"
      new(register) if register
    end

    def initialize(register) = @register = register

    def clauses = register.fetch("positive_postconditions") + register.fetch("negative_face")

    # What INVESTIGATE is told it may name.
    def inputs
      options = clauses.map { |row| {"id" => row["id"], "alternatives" => row["alternatives"]&.map { |option| option["id"] }}.compact }
      {"scope_clauses" => options, "declared_gap_ids" => gap_ids}
    end

    def correct(text)
      refused = text.to_enum(:scan, DIRECTIVE).map { Regexp.last_match }.select { |match| refused?(match) }.map { |match| match[:id] }.uniq
      [text.gsub(DIRECTIVE) { replacement(Regexp.last_match) }, *refused.map { |id| explain(id) }].join("\n\n")
    end

    def explain(id)
      kind = gap_ids.include?(id) ? "a declared gap, not a scope clause" : "not a scope clause"
      "#{id} is #{kind}: answer it in plain text, without a scope directive. Scope clauses: #{clause_ids.join(', ')}."
    end

    private

    attr_reader :register

    def clause_ids = clauses.map { |row| row["id"] }
    def gap_ids = register.fetch("declared_gaps", []).map { |row| row["id"] }

    def replacement(match)
      return match[0] unless refused?(match)
      "#{match[:lead]}a plain-text answer about #{match[:id]}#{choice(match[:detail])}"
    end

    # The reason or option a directive carried can be the choice being offered, so it stays in the question.
    def choice(detail)
      words, space = detail.to_s.sub(/\A\s*(?:--\s*)?(?=\S)/, "").match(/\A(.*?)(\s*)\z/).captures
      ["", "REASON"].include?(words) ? space : ": #{words}#{space}"
    end

    def refused?(match)
      id = match[:id]
      return false if clause_ids.include?(id) || PLACEHOLDERS.include?(id)
      gap_ids.include?(id) || !mention?(match)
    end

    def mention?(match)
      return true if PROSE.include?(match[:id])
      match[:detail].nil? && !match[:id].match?(ID_SHAPED) && match.pre_match.match?(NAMED)
    end
  end
end
