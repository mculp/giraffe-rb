# frozen_string_literal: true

require "json"
require_relative "field_assertions"
require_relative "audit_scope"
require_relative "ac_audit_verdict"

module PrGraph
  # A fresh-context auditor reads the ticket and candidate diff, so a thin outcome register cannot
  # hide cases the ticket asked for.
  class AcAuditContract
    class AuditError < ContractError
      include ContentError
    end

    ALLOWED_INPUTS = %w[triage_brief investigation_report repro_report].freeze
    CLAUSE_FIELDS = {
      "met" => %w[clause_id verdict evidence],
      "unmet" => %w[clause_id verdict reason],
      "unverifiable" => %w[clause_id verdict reason],
      "waived" => %w[clause_id verdict reason question_id]
    }.freeze
    MISSED_FIELDS = {
      "met" => %w[criterion source verdict evidence],
      "unmet" => %w[criterion source verdict reason]
    }.freeze

    def initialize(checks: Contracts::FieldAssertions.new(error_class: AuditError), scope_class: AuditScope)
      @checks = checks
      @scope_class = scope_class
    end

    def validate!(verification, clause_ids:, candidate_sha:, scope: [])
      audit = validate_shape!(verification, clause_ids: clause_ids, candidate_sha: candidate_sha, scope: scope)
      unmet = unmet_ids(audit["clauses"], field: "clause_id") + unmet_ids(audit["missed"], field: "criterion")
      checks.fail!("ac_audit found unmet criteria: #{unmet.join('; ')}") if unmet.any?
      audit
    end

    # A red VERIFY can save its audit before all criteria are met.
    def validate_shape!(verification, clause_ids:, candidate_sha:, scope: [])
      audit = audit_from(verification, candidate_sha: candidate_sha, scope: scope)
      validate_inputs!(audit["inputs"])
      validate_clauses!(audit, clause_ids: clause_ids, scope: scope)
      validate_missed!(audit["missed"])
      audit
    end

    private

    attr_reader :checks, :scope_class

    def audit_from(verification, candidate_sha:, scope:)
      checks.object!(verification, label: "verification")
      audit = fetch_audit(verification)
      checks.exact_fields!(audit, fields: audit_fields(scope), label: "ac_audit")
      checks.fail!("ac_audit must audit the current candidate #{candidate_sha}") unless audit["candidate_sha"] == candidate_sha
      audit
    end

    def fetch_audit(verification)
      audit = verification["ac_audit"]
      checks.fail!("VERIFY must record an ac_audit of the candidate against the ticket") unless audit
      audit
    end

    def validate_clauses!(audit, clause_ids:, scope:)
      validate_coverage!(clause_verdicts(audit["clauses"]), clause_ids: clause_ids)
      validate_scope!(audit, scope: scope)
    end

    def audit_fields(scope)
      fields = %w[candidate_sha inputs clauses missed]
      fields << "scope_rulings" unless scope.empty?
      fields
    end

    def unmet_ids(items, field:)
      items.select { |item| item["verdict"] == "unmet" }.map { |item| item[field] }
    end

    def validate_coverage!(verdicts, clause_ids:)
      duplicates = checks.duplicates(verdicts)
      checks.fail!("ac_audit rules on #{duplicates.join(', ')} more than once") if duplicates.any?
      validate_known!(verdicts - clause_ids)
      missing = clause_ids - verdicts
      checks.fail!("ac_audit has no verdict for clause(s): #{missing.join(', ')}") if missing.any?
    end

    def validate_known!(unknown)
      checks.fail!("ac_audit references unknown outcome clause(s): #{unknown.join(', ')}") if unknown.any?
    end

    def validate_scope!(audit, scope:)
      return if scope_class.new(scope).matches?(audit)

      checks.fail!("ac_audit scope rulings do not match the operator's INVESTIGATE answers")
    end

    def clause_verdicts(items)
      checks.array!(items, label: "ac_audit clauses").map.with_index do |item, index|
        clause_verdict!(item, label: "ac_audit clause #{index + 1}")
      end
    end

    def clause_verdict!(item, label:)
      build_verdict_validator.validate!(item, fields: CLAUSE_FIELDS, label: label)
      checks.text!(item["clause_id"], label: "#{label} clause_id")
    end

    def validate_missed!(items)
      checks.array!(items, label: "ac_audit missed").each_with_index { |item, index| validate_missed_entry!(item, label: "ac_audit missed criterion #{index + 1}") }
    end

    def validate_missed_entry!(item, label:)
      build_verdict_validator.validate!(item, fields: MISSED_FIELDS, label: label)
      checks.text!(item["criterion"], label: "#{label} criterion")
      checks.text!(item["source"], label: "#{label} source")
    end

    def validate_inputs!(inputs)
      checks.array!(inputs, label: "ac_audit inputs")
      checks.fail!("ac_audit inputs must include triage_brief") unless inputs.include?("triage_brief")
      foreign = inputs - ALLOWED_INPUTS
      checks.fail!("ac_audit must not read #{foreign.join(', ')}; it audits the ticket, not the plan or build") if foreign.any?
    end

    def build_verdict_validator
      Contracts::AcAuditVerdict.new(checks: checks)
    end
  end
end
