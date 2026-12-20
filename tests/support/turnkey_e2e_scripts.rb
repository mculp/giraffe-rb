# frozen_string_literal: true

# Scripted workflow responses for TurnkeyE2eTest real subprocess scenarios.
module TurnkeyE2eScripts
  CLAUSES = %w[outcome:fix constraint:existing].freeze

  def ruby_lifecycle_script
    {"triage" => [{"questions" => ["Target tone?", "Keep API?"]}, triage_clear],
     "investigate" => Array.new(3) { {"questions" => [], "summary" => "Bug is in lib/greeter.rb", "findings" => []} },
     "plan" => [plan_payload("lib/greeter.rb:1")], "build" => ruby_build_passes,
     "review" => Array.new(2) { {"questions" => [], "summary" => "Looks good", "findings" => []} },
     "audit" => Array.new(2) { audit_payload("lib/greeter.rb:1") }, "pr_body" => Array.new(3) { pr_body_payload }}
  end

  def ruby_build_passes
    [{"output" => {"questions" => [], "summary" => "Fixed greeting"}, "writes" => {"lib/greeter.rb" => "module Greeter\n  def self.greet = 'hello'\nend\n"}},
     {"output" => {"questions" => [], "summary" => "Added CI repair marker"}, "writes" => {"lib/greeter.rb" => "# CI_REPAIR_MARKER\nmodule Greeter\n  def self.greet = 'hello'\nend\n"}}]
  end

  def node_verify_script
    {"triage" => [triage_clear], "investigate" => Array.new(3) { {"questions" => [], "summary" => "Bug is in math.mjs", "findings" => []} },
     "plan" => [plan_payload("math.mjs:1")], "build" => node_build_pass,
     "review" => [{"questions" => [], "summary" => "Looks good", "findings" => []}], "audit" => [audit_payload("math.mjs:1")]}
  end

  def node_build_pass
    [{"output" => {"questions" => [], "summary" => "Fixed addition"}, "writes" => {"math.mjs" => "export function add(a, b) { return a + b; }\n"}}]
  end

  def triage_clear
    {"questions" => [], "summary" => "Fix library bug", "ui" => false, "bug" => false, "outcome_register" => outcome_register}
  end

  def outcome_register
    {"why" => "Fix broken behavior.", "actors" => [{"id" => "actor:user", "situation" => "Calling library"}],
     "positive_postconditions" => [{"id" => CLAUSES[0], "statement" => "Library returns expected value."}],
     "negative_face" => [{"id" => CLAUSES[1], "statement" => "Public signature stays unchanged."}], "declared_gaps" => []}
  end

  def plan_payload(ref)
    step = {"id" => "fix", "classification" => "CONFORM", "intent" => "Fix bug", "outcome_ids" => CLAUSES,
            "evidence" => [{"role" => "existing_pattern", "kind" => "codebase", "ref" => ref, "claim" => "Target method"}]}
    coverage = CLAUSES.map { |id| {"outcome_id" => id, "status" => "planned", "planned_node" => "VERIFY", "strategy" => "Run tests"} }
    {"questions" => [], "ui" => false, "implementation_plan" => {"steps" => [step]}, "test_plan" => {"coverage" => coverage}}
  end

  def audit_payload(ref)
    rows = CLAUSES.map { |id| {"clause_id" => id, "verdict" => "met", "evidence" => [{"ref" => ref, "note" => "Tests pass"}]} }
    {"questions" => [], "clauses" => rows, "missed" => [], "screens" => []}
  end

  def pr_body_payload
    {"questions" => [], "title" => "Fix greeter", "body" => "## Description\nFixes greeter.\n\n## Notes\nMinitest passes."}
  end
end
