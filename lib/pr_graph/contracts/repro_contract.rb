# frozen_string_literal: true

require "json"
require_relative "field_assertions"
require_relative "regression_runs"
require_relative "repro_plan"

module PrGraph
  # The plan starts from the code path the reported steps actually take.
  class ReproContract
    class ReproError < ContractError
      include ContentError
    end

    STATUSES = %w[reproduced not_reproduced not_applicable].freeze
    FIELDS = {
      "reproduced" => %w[status base_sha steps expected observed code_path evidence clause_ids rerun],
      "not_reproduced" => %w[status base_sha steps expected observed evidence reason],
      "not_applicable" => %w[status base_sha reason]
    }.freeze
    SHA = /\A[0-9a-f]{40}\z/

    def initialize(checks: Contracts::FieldAssertions.new(error_class: ReproError), runs_class: Contracts::RegressionRuns)
      @checks = checks
      @runs_class = runs_class
    end

    def validate_report!(report, clause_ids:, input_sha:)
      validate_header!(report, input_sha: input_sha)
      checks.text!(report["reason"], label: "repro report reason") if report.key?("reason")
      validate_observation!(report) unless report["status"] == "not_applicable"
      validate_reproduction!(report, clause_ids: clause_ids) if report["status"] == "reproduced"
      report
    end

    # Every clause the repro exercised must be proven again on the candidate during VERIFY.
    def validate_plan!(report, implementation_plan:, test_plan:)
      build_plan_validator.validate!(report, implementation_plan: implementation_plan, test_plan: test_plan)
    end

    # A green VERIFY records the committed regression spec failing on the base and passing on the candidate.
    def validate_regression!(report, verification:, candidate_sha:, changed_paths:)
      return unless report.fetch("status") == "reproduced"

      regression = regression_from(verification, changed_paths: changed_paths)
      runs_class.new(regression, checks: checks).validate_proof!(base_sha: report.fetch("base_sha"), candidate_sha: candidate_sha)
    end

    def validate_regression_shape!(report, verification:, candidate_sha:, changed_paths:)
      return unless report.fetch("status") == "reproduced"

      regression = regression_from(verification, changed_paths: changed_paths)
      runs_class.new(regression, checks: checks).validate_shape!(base_sha: report.fetch("base_sha"), candidate_sha: candidate_sha)
    end

    private

    attr_reader :checks, :runs_class

    def validate_header!(report, input_sha:)
      checks.object!(report, label: "repro report")
      status = report["status"]
      checks.fail!("repro report status must be one of #{STATUSES.join(', ')}") unless STATUSES.include?(status)
      checks.exact_fields!(report, fields: FIELDS.fetch(status), label: "#{status} repro report")
      validate_base!(report["base_sha"], input_sha: input_sha)
    end

    def validate_base!(base_sha, input_sha:)
      checks.fail!("repro report base_sha must be a full commit SHA") unless base_sha.to_s.match?(SHA)
      checks.fail!("repro report base_sha must match the artifact input SHA") unless base_sha == input_sha
    end

    def validate_observation!(report)
      validate_entries!(report["steps"], field: "steps", entry: "step")
      checks.text!(report["expected"], label: "repro report expected")
      checks.text!(report["observed"], label: "repro report observed")
      evidence = checks.nonempty_array!(report["evidence"], label: "repro report evidence")
      evidence.each_with_index { |item, index| validate_evidence!(item, label: "repro evidence #{index + 1}") }
    end

    def validate_evidence!(item, label:)
      checks.exact_fields!(item, fields: %w[command excerpt], label: label)
      checks.text!(item["command"], label: "#{label} command")
      checks.text!(item["excerpt"], label: "#{label} excerpt")
    end

    def validate_reproduction!(report, clause_ids:)
      validate_entries!(report["code_path"], field: "code_path", entry: "code_path")
      checks.text!(report["rerun"], label: "repro report rerun")
      ids = checks.nonempty_array!(report["clause_ids"], label: "repro report clause_ids")
      ids.each { |id| validate_clause!(id, clause_ids: clause_ids) }
    end

    def validate_entries!(entries, field:, entry:)
      checks.nonempty_array!(entries, label: "repro report #{field}").each_with_index do |value, index|
        checks.text!(value, label: "repro #{entry} #{index + 1}")
      end
    end

    def validate_clause!(id, clause_ids:)
      checks.text!(id, label: "repro clause id")
      checks.fail!("repro report references unknown outcome clause #{id}") unless clause_ids.include?(id)
    end

    def regression_from(verification, changed_paths:)
      checks.object!(verification, label: "verification")
      regression = required_regression(verification)
      checks.exact_fields!(regression, fields: %w[spec base candidate], label: "regression")
      validate_spec!(regression["spec"], changed_paths: changed_paths)
      regression
    end

    def required_regression(verification)
      regression = verification["regression"]
      checks.fail!("VERIFY must record the regression spec run for the reproduced bug") unless regression
      regression
    end

    def build_plan_validator
      Contracts::ReproPlan.new(checks: checks)
    end

    def validate_spec!(spec, changed_paths:)
      checks.text!(spec, label: "regression spec")
      checks.fail!("regression spec must be a file path, not a command or filter: #{spec}") if spec.match?(/\s/)
      checks.fail!("regression spec #{spec} must be added or changed by the candidate") unless changed_paths.include?(spec)
    end
  end
end
