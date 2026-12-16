# frozen_string_literal: true

require "json"
require_relative "field_assertions"
require_relative "spec_paths"
require_relative "spec_audit_item"
require_relative "spec_audit_coverage"

module PrGraph
  # Validates the spec-value audit a green VERIFY carries.
  #
  # Every example in a spec file the candidate adds or changes is classified against the five ways a
  # spec fails to pin behavior, and its named behavior is mutated to prove the spec goes red. A spec
  # that restates the code it covers passes review and CI while catching nothing.
  class SpecAuditContract
    class SpecAuditError < ContractError
      include ContentError
    end

    CLASSES = %w[
      restates_literal
      framework_behavior
      mocks_subject
      duplicate_or_unplanned
      passes_without_change
    ].freeze
    MUTATION_RESULTS = %w[fail pass skipped].freeze
    UNPROVED_MUTATIONS = {"pass" => "passes_without_change", "skipped" => "untested"}.freeze
    SPEC_PATH = Contracts::SpecPaths::SPEC_PATH
    SOURCE_FILE = Contracts::SpecPaths::SOURCE_FILE
    HIDDEN_PATH = Contracts::SpecPaths::HIDDEN_PATH
    TEST_CODE = Contracts::SpecPaths::TEST_CODE
    EXECUTABLE_PATH = Contracts::SpecPaths::EXECUTABLE_PATH
    SHEBANG = Contracts::SpecPaths::SHEBANG

    def self.spec_path?(path) = Contracts::SpecPaths.spec_path?(path)
    def self.production_source?(path, root: nil) = Contracts::SpecPaths.production_source?(path, root: root)
    def self.tracked_executable?(path, root:) = Contracts::SpecPaths.tracked_executable?(path, root: root)
    def self.regular_file_in_root?(path, root:) = Contracts::SpecPaths.regular_file_in_root?(path, root: root)
    def self.tracked_file?(path, root:) = Contracts::SpecPaths.tracked_file?(path, root: root)
    def self.recognized_shebang?(path) = Contracts::SpecPaths.recognized_shebang?(path)
    def self.changed_spec_paths(worktree, base_sha:, candidate:) = Contracts::SpecPaths.changed_spec_paths(worktree, base_sha: base_sha, candidate: candidate)

    def initialize(checks: Contracts::FieldAssertions.new(error_class: SpecAuditError))
      @checks = checks
    end

    def validate!(verification, candidate_sha:, base_sha:, spec_paths:)
      audit = validate_shape!(verification, candidate_sha: candidate_sha, base_sha: base_sha, spec_paths: spec_paths)
      flagged = flagged_specs(audit["specs"])
      checks.fail!("spec_audit flagged spec(s) that do not pin behavior: #{flagged.join('; ')}") if flagged.any?
      audit
    end

    # Older artifacts and accepted model outputs can still carry the legacy model-authored class.
    def self.findings(spec)
      (spec["classes"].to_a - ["passes_without_change"]) + [UNPROVED_MUTATIONS[spec.dig("mutation", "result")]].compact
    end

    # Everything except the pass rule, so a red VERIFY's audit can be saved and a malformed one is refused
    # while it can still be corrected. base_sha and spec_paths are nil when the run cannot derive them yet.
    def validate_shape!(verification, candidate_sha:, base_sha: nil, spec_paths: nil)
      audit = audit_from(verification, candidate_sha: candidate_sha, base_sha: base_sha)
      refs = audited_refs(audit.fetch("specs"))
      build_coverage.validate_audit!(refs, spec_paths: spec_paths)
      audit
    end

    # Deterministic checks on a proposal before any mutation proof is paid for: it needs no mutation change or result.
    def validate_proposal!(specs, candidate_sha:, base_sha:, spec_paths:)
      require_shas!(candidate_sha, base_sha: base_sha)
      refs = proposed_refs(specs)
      build_coverage.validate_proposal!(refs, spec_paths: spec_paths)
      refs
    end

    private

    attr_reader :checks

    def flagged_specs(specs)
      specs.filter_map do |spec|
        classes = self.class.findings(spec)
        "#{spec['ref']} (#{classes.uniq.join(', ')})" if classes.any?
      end
    end

    def audit_from(verification, candidate_sha:, base_sha:)
      checks.object!(verification, label: "verification")
      audit = required_audit(verification)
      checks.exact_fields!(audit, fields: %w[candidate_sha base_sha specs], label: "spec_audit")
      validate_audit_base!(audit, candidate_sha: candidate_sha, base_sha: base_sha)
      audit
    end

    def required_audit(verification)
      audit = verification["spec_audit"]
      checks.fail!("VERIFY must record a spec_audit of the specs the candidate adds or changes") unless audit
      audit
    end

    def build_item_validator
      Contracts::SpecAuditItem.new(checks: checks, classes: CLASSES, mutation_results: MUTATION_RESULTS)
    end

    def validate_audit_base!(audit, candidate_sha:, base_sha:)
      checks.fail!("spec_audit must audit the current candidate #{candidate_sha}") unless audit["candidate_sha"] == candidate_sha
      require_sha!(audit["base_sha"], label: "spec_audit base_sha")
      return unless base_sha && audit["base_sha"] != base_sha

      checks.fail!("spec_audit must diff against the run's base #{base_sha}, not #{audit['base_sha']}")
    end

    def audited_refs(specs)
      validator = build_item_validator
      checks.array!(specs, label: "spec_audit specs").map.with_index do |spec, index|
        validator.validate!(spec, label: "spec_audit spec #{index + 1}")
      end
    end

    def require_shas!(candidate_sha, base_sha:)
      require_sha!(candidate_sha, label: "spec_audit candidate_sha")
      require_sha!(base_sha, label: "spec_audit base_sha")
    end

    def proposed_refs(specs)
      validator = build_item_validator
      checks.array!(specs, label: "spec_audit specs").map.with_index do |spec, index|
        validator.validate_proposal!(spec, label: "spec_audit spec #{index + 1}")
      end
    end

    def require_sha!(value, label:)
      checks.fail!("#{label} must be a full 40-character Git SHA") unless value.is_a?(String) && value.match?(/\A\h{40}\z/)
    end

    def build_coverage
      Contracts::SpecAuditCoverage.new(checks: checks)
    end
  end
end
