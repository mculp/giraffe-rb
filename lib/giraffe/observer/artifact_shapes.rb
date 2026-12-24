# frozen_string_literal: true

module Giraffe
  class Observer
    # The fields of each artifact family the panel may display, by family. A leaf names the one scalar type it accepts.
    module ArtifactShapes
      SANDI = {exit_code: :integer, raw_offenses: :integer, baseline_limit: :integer, rule4_files: :integer,
               delta_vs_base: :integer, ratchet_active: :boolean, tighten_available: :boolean, summary: :text}.freeze
      CHECK = {label: :text, exit_code: :integer, sandi: SANDI}.freeze
      MUTATION_PROOF = {ref: :text, exit_code: :integer}.freeze
      EVIDENCE = {ref: :text, note: :text}.freeze
      RULING = {clause_id: :text, criterion: :text, source: :text, verdict: :text, reason: :text, question_id: :text, evidence: [EVIDENCE]}.freeze
      SCOPE = {clause_id: :text, action: :text, alternative_id: :text, reason: :text, question_id: :text,
               attempt_id: :text, answer_revision: :integer}.freeze
      OUTCOME = {id: :text, statement: :text, alternatives: [{id: :text, statement: :text}]}.freeze
      INVESTIGATION = {summary: :text, findings: [{ref: :text, claim: :text}]}.freeze
      REGRESSION_RESULT = {sha: :sha, result: :text, exit_code: :integer}.freeze
      DELIVERY = {candidate_sha: :sha, pr_number: :integer, observed_at: :text, status: :text}.freeze
      TOOL_RESULT = {tool: :text, role: :text, reason_code: :text,
                     outputs: {pass: :boolean, summary: :text, errors: [:text], warnings: [:text], tests: [{path: :text, reason: :text}],
                               fallback: :boolean, reason: :text, ran: [:text], regressed: [:text], excerpt: :text}}.freeze
      SHAPES = {
        "tool_result" => TOOL_RESULT,
        "triage_brief" => {
          summary: :text, ui: :boolean, bug: :boolean,
          ticket: {id: :text, title: :text, pull_request: {repository: :text, number: :integer, base_sha: :sha, head_sha: :sha}},
          outcome_register: {why: :text, actors: [{id: :text, situation: :text}],
                             positive_postconditions: [OUTCOME], negative_face: [OUTCOME], declared_gaps: [{id: :text, reason: :text}]}
        },
        "investigation_report" => {reports: {ticket: INVESTIGATION, prior_art: INVESTIGATION, codebase: INVESTIGATION}, scope_rulings: [SCOPE]},
        "implementation_plan" => {steps: [{id: :text, classification: :text, intent: :text, outcome_ids: [:text],
                                          evidence: [{role: :text, kind: :text, ref: :text, claim: :text, reason: :text, searched: [:text]}]}]},
        "test_plan" => {coverage: [{outcome_id: :text, status: :text, planned_node: :text, strategy: :text, reason: :text}],
                         scenarios: [{id: :text, name: :text, outcome_ids: [:text], steps: [:text], expected: :text}]},
        "worktree_manifest" => {branch: :text, base_sha: :sha, repo_subdir: :text, hydrated: [{path: :text, mode: :text}],
                                setup_commands: [{label: :text, exit_code: :integer}]},
        "repro_report" => {status: :text, reason: :text, base_sha: :sha, expected: :text, observed: :text,
                           steps: [:text], code_path: [:text], clause_ids: [:text], rerun: :text},
        "build_manifest" => {candidate_sha: :sha, base_sha: :sha, steps: [:text], checks: [CHECK]},
        "verification" => {
          candidate_sha: :sha, failures: :integer, reason: :check_reason, checks: [CHECK],
          ac_audit: {candidate_sha: :sha, clauses: [RULING], missed: [RULING], scope_rulings: [SCOPE]},
          screens: [{name: :text, verdict: :text, note: :text}],
          screenshots: [{name: :text, sha256: :sha, bytes: :integer}],
          spec_audit: {candidate_sha: :sha, base_sha: :sha,
                       specs: [{ref: :text, behavior: :text, classes: [:text], mutation: {result: :text}}]},
          mutation_proofs: [MUTATION_PROOF], regression: {spec: :text, base: REGRESSION_RESULT, candidate: REGRESSION_RESULT}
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
        "browser_review" => DELIVERY.merge(scenarios: [{id: :text, name: :text, status: :text}],
                                           seed_manifest: {seeded: :boolean, script_sha256: :digest}),
        "description" => DELIVERY.merge(diff_sha256: :digest, body_sha256: :digest, edited: :boolean,
                                        proof_sha256: :digest, missing_clause_ids: [:text]),
        "done_manifest" => DELIVERY.merge(gates: [{node: :text, status: :text}], skipped_gates: [{node: :text, reason: :text, rule: :text}],
                                              retries: [{loop: :text, trigger: :text, attempt: :integer, remaining: :integer, reason: :text}])
      }.freeze
    end
  end
end
