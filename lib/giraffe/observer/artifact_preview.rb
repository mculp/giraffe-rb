# frozen_string_literal: true

module Giraffe
  class Observer
    # Shapes enumerate fields the panel may display. A leaf accepts only its
    # declared scalar type, so an unexpected nested object cannot bypass filtering.
    class ArtifactPreview
      CHECK = {exit_code: :integer}.freeze
      EVIDENCE = {ref: :text, note: :text}.freeze
      RULING = {clause_id: :text, criterion: :text, source: :text, verdict: :text, reason: :text, evidence: [EVIDENCE]}.freeze
      INVESTIGATION = {summary: :text, findings: [{ref: :text, claim: :text}]}.freeze
      REGRESSION_RESULT = {sha: :sha, result: :text, exit_code: :integer}.freeze
      DELIVERY = {candidate_sha: :sha, pr_number: :integer, observed_at: :text, status: :text}.freeze
      SHAPES = {
        "triage_brief" => {
          summary: :text, ui: :boolean, bug: :boolean,
          ticket: {id: :text, title: :text, pull_request: {repository: :text, number: :integer, base_sha: :sha, head_sha: :sha}},
          outcome_register: {why: :text, actors: [{id: :text, situation: :text}],
                             positive_postconditions: [{id: :text, statement: :text}],
                             negative_face: [{id: :text, statement: :text}], declared_gaps: [{id: :text, reason: :text}]}
        },
        "investigation_report" => {reports: {ticket: INVESTIGATION, prior_art: INVESTIGATION, codebase: INVESTIGATION}},
        "implementation_plan" => {steps: [{id: :text, classification: :text, intent: :text, outcome_ids: [:text],
                                          evidence: [{role: :text, kind: :text, ref: :text, claim: :text, reason: :text, searched: [:text]}]}]},
        "test_plan" => {coverage: [{outcome_id: :text, status: :text, planned_node: :text, strategy: :text, reason: :text}]},
        "worktree_manifest" => {branch: :text, base_sha: :sha},
        "repro_report" => {status: :text, reason: :text, base_sha: :sha, expected: :text, observed: :text,
                           steps: [:text], code_path: [:text], clause_ids: [:text], rerun: :text},
        "build_manifest" => {candidate_sha: :sha, base_sha: :sha, steps: [:text], checks: [CHECK]},
        "verification" => {
          candidate_sha: :sha, failures: :integer, reason: :check_reason, checks: [CHECK],
          ac_audit: {candidate_sha: :sha, clauses: [RULING], missed: [RULING]},
          screens: [{name: :text, verdict: :text, note: :text}],
          screenshots: [{name: :text, sha256: :sha, bytes: :integer}],
          spec_audit: {candidate_sha: :sha, base_sha: :sha,
                       specs: [{ref: :text, behavior: :text, classes: [:text], mutation: {result: :text}}]},
          mutation_proofs: [CHECK], regression: {spec: :text, base: REGRESSION_RESULT, candidate: REGRESSION_RESULT}
        },
        "self_review" => {candidate_sha: :sha, reviews: [{summary: :text,
                                                         findings: [{id: :text, severity: :text, file: :text, reason: :text}]}]},
        "publish_manifest" => {action: :text, observed_at: :text, repository: {name_with_owner: :text},
                               pull_request: {number: :integer, state: :text, is_draft: :boolean, base_ref: :text,
                                              head_ref: :text, head_sha: :sha, updated_at: :text}},
        "ci_result" => DELIVERY.merge(overall: :text, authoritative_run_ids: [:text],
                                      checks: [{logical_id: :text, run_id: :text, attempt: :integer, state: :text, terminal: :boolean}]),
        "bot_feedback" => DELIVERY.merge(overall: :text, feedback: [{feedback_id: :text, kind: :text, resolution_state: :text}],
                                         ledger: [{feedback_id: :text, decision: :text, candidate_sha: :sha, processed_at: :text}]),
        "validation" => DELIVERY.merge(exit_code: :integer),
        "browser_review" => DELIVERY.merge(scenarios: [{name: :text, status: :text}],
                                           seed_manifest: {seeded: :boolean, script_sha256: :digest}),
        "description" => DELIVERY.merge(diff_sha256: :digest, body_sha256: :digest, edited: :boolean),
        "done_manifest" => DELIVERY.merge(gates: [{node: :text, status: :text}], skipped_gates: [{node: :text, reason: :text, rule: :text}])
      }.freeze

      MAX_PREVIEW_BYTES = 60 * 1024
      PREVIEW_LIMITS = [[2048, 24], [1024, 12], [512, 6], [256, 3], [128, 1]].freeze
      DIGEST_PATTERNS = {sha: PrGraph::EventLog::GIT_SHA, digest: /\A[0-9a-f]{64}\z/}.freeze
      ABSOLUTE_PATH = %r{(?:\A|[^\p{Alnum}_./+<-])(?:file:|(?:[A-Z]:|~)?[/\\])[^\s`'")\]>]}i
      SCREEN_FAILURE = "A screen check failed"
      BASELINE_FAILURE = "An unmutated spec failed from a clean checkout"
      BASELINE_PATTERN = / fails from a clean checkout with no mutation applied \(exit -?\d+\):/

      def self.supports?(family) = SHAPES.key?(family)

      def initialize(family, source)
        @shape, @source = SHAPES.fetch(family), source
      end

      def content
        PREVIEW_LIMITS.lazy.filter_map { |limits| preview_at(limits) }.first
      end

      def limited?(content) = content != @source

      private

      def preview_at(limits)
        @text_bytes, @items = limits
        preview = object(@shape, @source)
        preview if JSON.pretty_generate(preview).bytesize <= MAX_PREVIEW_BYTES
      end

      def object(shape, value)
        return unless value.is_a?(Hash)
        shape.to_h { |key, field| [key.to_s, project(field, value[key.to_s])] }.compact
      end

      def project(shape, value)
        return omit_empty(object(shape, value)) if shape.is_a?(Hash)
        return list(shape.first, value) if shape.is_a?(Array)
        scalar(shape, value)
      end

      def list(item, value)
        return unless value.is_a?(Array)
        items = value.first(@items).map { |entry| project(item, entry) }.compact
        items unless items.empty? && !value.empty?
      end

      def omit_empty(value)
        value if value && !value.empty?
      end

      def scalar(kind, value)
        return value if kind == :integer && value.is_a?(Integer) && value.bit_length <= 53
        return value if kind == :boolean && (value == true || value == false)
        return value if value.is_a?(String) && DIGEST_PATTERNS[kind]&.match?(value)
        return text(value) if kind == :text
        check_reason(value) if kind == :check_reason
      end

      def check_reason(value)
        return SCREEN_FAILURE if value.is_a?(String) && value.start_with?("#{SCREEN_FAILURE}:")
        return BASELINE_FAILURE if value.is_a?(String) && BASELINE_PATTERN.match?(value)
        text(value)
      end

      def text(value)
        return unless value.is_a?(String) && !value.strip.empty? && !ABSOLUTE_PATH.match?(value)
        return value if value.bytesize <= @text_bytes
        value.byteslice(0, @text_bytes - 3).scrub("") + "…"
      end
    end
    private_constant :ArtifactPreview
  end
end
