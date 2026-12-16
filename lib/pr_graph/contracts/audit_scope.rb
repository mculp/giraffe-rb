# frozen_string_literal: true

require_relative "../../../scripts/event_log"

module PrGraph
  # The effective operator rulings for an audit. A waiver is an attributed
  # disposition, and can never stand in for evidence of a passing clause.
  class AuditScope
    CLAUSE_GROUPS = %w[positive_postconditions negative_face].freeze

    def self.rulings_from(report, attempt_id:)
      rows = report.fetch("scope_rulings", [])
      unless rows.is_a?(Array) && rows.all? { |row| row.is_a?(Hash) && row["attempt_id"] == attempt_id }
        raise InvalidContent, "scope rulings must be attributed to the recorded INVESTIGATE attempt"
      end
      rows
    end

    def initialize(rulings)
      @rulings = rulings
      @by_clause = rulings.to_h { |row| [row.fetch("clause_id"), row] }
    end

    def required(clauses) = clauses - waiver_rows.map { |row| row["clause_id"] }

    def inputs(brief)
      return {"triage_brief" => brief} if rulings.empty?
      {"triage_brief" => brief.merge("outcome_register" => scoped_register(brief)), "scope_rulings" => rulings}
    end

    def record(audit)
      return audit if rulings.empty?
      active = audit.fetch("clauses").reject { |row| by_clause.dig(row["clause_id"], "action") == "waive" }
      audit.merge("scope_rulings" => rulings, "clauses" => active + waiver_rows, "inputs" => audit.fetch("inputs") + ["investigation_report"])
    end

    def matches?(audit)
      audit.fetch("scope_rulings", []) == rulings &&
        audit.fetch("clauses").select { |row| row["verdict"] == "waived" } == waiver_rows
    end

    def waivers
      @waivers ||= waived_rulings.to_h do |row|
        [row.fetch("clause_id"), row.slice("reason", "question_id", "attempt_id", "answer_revision")]
      end
    end

    private

    attr_reader :rulings, :by_clause

    def waiver_rows
      @waiver_rows ||= waived_rulings.map do |row|
        row.slice("clause_id", "reason", "question_id").merge("verdict" => "waived")
      end
    end

    def waived_rulings
      rulings.select { |row| row["action"] == "waive" }
    end

    def scoped_register(brief)
      register = brief.fetch("outcome_register")
      groups = register.slice(*CLAUSE_GROUPS).transform_values { |clauses| clauses.filter_map { |row| effective_clause(row) } }
      register.merge(groups)
    end

    def effective_clause(clause)
      ruling = by_clause[clause["id"]]
      return clause unless ruling
      return if ruling["action"] == "waive"
      clause.merge("alternatives" => selected_alternatives(clause, ruling: ruling))
    end

    def selected_alternatives(clause, ruling:)
      clause.fetch("alternatives").select { |option| option["id"] == ruling["alternative_id"] }
    end
  end
end
