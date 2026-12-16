# frozen_string_literal: true

module ControlVerifyResponses
  private def ticket = {"id" => "DEMO-1", "title" => "Show the requested greeting", "description" => "Show fixed and preserve existing inputs."}
  private def clauses = %w[outcome:greeting constraint:input]
  private def copy(value) = Marshal.load(Marshal.dump(value))
  private def calls_to(role) = runner.calls.select { |call| call[:step] == role }

  private def script(writes_a_spec: false)
    data = {"triage" => [triage], "investigate" => Array.new(3) { {"questions" => [], "summary" => "Greeting is in app.rb", "findings" => []} },
            "plan" => [plan], "review" => [{"questions" => [], "summary" => "No blocking findings", "findings" => []}] * 2,
            "audit" => [audit("met")], "build" => [build_writing(writes_a_spec), nothing_to_change, nothing_to_change],
            "pr_body" => [{"questions" => [], "title" => "Show requested greeting", "body" => "## Description\nChanges greeting.\n\n## Notes\nExecutable checks passed."}]}
    data
  end

  private def triage
    {"questions" => [], "summary" => "A requested greeting change", "ui" => false, "bug" => false, "outcome_register" => {
      "why" => "People need the requested greeting.", "actors" => [{"id" => "actor:user", "situation" => "A person reading a greeting."}],
      "positive_postconditions" => [{"id" => clauses[0], "statement" => "People see the requested greeting."}],
      "negative_face" => [{"id" => clauses[1], "statement" => "Existing input remains readable."}], "declared_gaps" => []}}
  end

  private def plan
    {"questions" => [], "ui" => false,
     "implementation_plan" => {"steps" => [{"id" => "greeting", "classification" => "CONFORM", "intent" => "Change greeting and preserve input behavior",
                                            "outcome_ids" => clauses, "evidence" => [{"role" => "existing_pattern", "kind" => "codebase", "ref" => "app.rb:1", "claim" => "Greeting is emitted here"}]}]},
     "test_plan" => {"coverage" => clauses.map { |id| {"outcome_id" => id, "status" => "planned", "planned_node" => "VERIFY", "strategy" => "Execute the greeting check"} }}}
  end

  # A spec in the diff is what would make VERIFY ask for a spec audit and prove mutations, were it not stopped.
  private def build_writing(writes_a_spec)
    writes = {"app.rb" => "puts 'fixed'\n"}
    writes["test/greeting_test.rb"] = "puts 'spec'\n" if writes_a_spec
    {"output" => {"questions" => [], "summary" => "Updated greeting"}, "writes" => writes}
  end

  private def nothing_to_change = {"output" => {"questions" => [], "summary" => "Nothing to change"}}

  private def audit(verdict, reason: "Executed checks pass")
    rows = clauses.map { |id| {"clause_id" => id, "verdict" => "met", "evidence" => [{"ref" => "app.rb:1", "note" => reason}]} }
    rows[0] = {"clause_id" => clauses[0], "verdict" => verdict, "reason" => reason} unless verdict == "met"
    {"questions" => [], "clauses" => rows, "missed" => [], "screens" => []}
  end
end
