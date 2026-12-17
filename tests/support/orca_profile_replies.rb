# frozen_string_literal: true

module OrcaProfileReplies
  private

  def ticket = {"id" => "DEMO-1", "title" => "Fix greeting", "description" => "Return fixed greeting from app.rb."}
  def clauses = %w[outcome:greeting constraint:input]

  def scripted_responses
    {"triage" => [triage_reply], "investigate" => Array.new(3) { {"questions" => [], "summary" => "Looked at app.rb", "findings" => []} },
     "plan" => [plan_reply], "build" => [build_reply], "review" => [{"questions" => [], "summary" => "Clean", "findings" => []}],
     "audit" => [audit_reply], "spec_audit" => [spec_audit_reply], "pr_body" => [pr_body_reply]}
  end

  def triage_reply
    {"questions" => [], "summary" => "Fix greeting", "ui" => false, "bug" => false, "outcome_register" => {
      "why" => "Greeting should say fixed.", "actors" => [{"id" => "actor:user", "situation" => "Reads greeting."}],
      "positive_postconditions" => [{"id" => clauses[0], "statement" => "Greeting returns fixed."}],
      "negative_face" => [{"id" => clauses[1], "statement" => "Existing app file stays readable."}], "declared_gaps" => []}}
  end

  def plan_reply
    {"questions" => [], "ui" => false, "implementation_plan" => {"steps" => [plan_step]},
     "test_plan" => {"coverage" => clauses.map { |id| {"outcome_id" => id, "status" => "planned", "planned_node" => "VERIFY", "strategy" => "Run bin/test"} }}}
  end

  def plan_step
    {"id" => "fix-greeting", "classification" => "CONFORM", "intent" => "Update greeting to fixed",
     "outcome_ids" => clauses, "evidence" => [{"role" => "existing_pattern", "kind" => "codebase", "ref" => "app.rb:1", "claim" => "Greeting is defined here"}]}
  end

  def build_reply
    {"output" => {"questions" => [], "summary" => "Updated greeting"},
     "writes" => {"app.rb" => "def greeting = 'fixed'\n", "test/app_test.rb" => "require_relative '../app'\nabort unless greeting == 'fixed'\n"}}
  end

  def audit_reply
    {"questions" => [], "clauses" => clauses.map { |id| {"clause_id" => id, "verdict" => "met", "evidence" => [{"ref" => "app.rb:1", "note" => "Returns fixed"}]} },
     "missed" => [], "screens" => []}
  end

  def spec_audit_reply
    patch = "--- a/app.rb\n+++ b/app.rb\n@@ -1 +1 @@\n-def greeting = 'fixed'\n+def greeting = 'broken'\n"
    {"questions" => [], "specs" => [{"ref" => "test/app_test.rb:1", "behavior" => "Pins greeting output", "classes" => [], "patch" => patch}]}
  end

  def pr_body_reply
    {"questions" => [], "title" => "Fix greeting", "body" => "## Description\nFixed greeting.\n\n## Notes\nChecks pass."}
  end

  def sample_pr_payload(base_sha:, head_sha:)
    {"number" => 9, "state" => "OPEN", "url" => "https://github.com/example/app/pull/9", "title" => "Demo PR",
     "body" => "PR description", "baseRefOid" => base_sha, "headRefOid" => head_sha, "baseRefName" => "main",
     "headRefName" => "feat/pr-9", "isCrossRepository" => false, "headRepository" => {"name" => "app"},
     "headRepositoryOwner" => {"login" => "example"}, "comments" => [], "reviews" => []}
  end
end
