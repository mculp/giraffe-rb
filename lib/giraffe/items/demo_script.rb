# frozen_string_literal: true

module Giraffe
  module Items
    # Provides deterministic scripted runner responses and workflow definition for the local Orca Items demo.
    module DemoScript
      CLAUSES = %w[outcome:greeting constraint:polite].freeze
      TICKET = {"id" => "DEMO-1", "title" => "Polite greeting", "description" => "Print a polite greeting with please."}.freeze

      module_function

      def workflow
        {"name" => "Orca Items Demo", "finish" => "PUBLISH",
         "skips" => [{"node" => "REPRODUCE", "reason" => "Feature change verified by executable checks and lint"}],
         "nodes" => [{"id" => "w-human-approval", "kind" => "approval", "name" => "Human Approval",
                      "before" => "PUBLISH", "after" => [], "prompt" => "Approve verified candidate for publication?"}]}
      end

      def script
        {"triage" => [triage], "investigate" => Array.new(3) { {"questions" => [], "summary" => "Greeting lives in app.rb", "findings" => []} },
         "plan" => [plan], "build" => builds,
         "review" => Array.new(2) { {"questions" => [], "summary" => "No blocking findings", "findings" => []} },
         "audit" => [audit], "pr_body" => [pr_body]}
      end

      def triage
        {"questions" => [], "summary" => "Add polite greeting", "ui" => false, "bug" => false, "outcome_register" => {
          "why" => "Users expect a polite greeting.", "actors" => [{"id" => "actor:user", "situation" => "A person reading the greeting."}],
          "positive_postconditions" => [{"id" => CLAUSES[0], "statement" => "Output includes greeting."}],
          "negative_face" => [{"id" => CLAUSES[1], "statement" => "Output includes please."}], "declared_gaps" => []}}
      end

      def plan
        {"questions" => [], "ui" => false,
         "implementation_plan" => {"steps" => [{"id" => "greeting", "classification" => "CONFORM", "intent" => "Emit polite greeting",
                                                "outcome_ids" => CLAUSES, "evidence" => [{"role" => "existing_pattern", "kind" => "codebase", "ref" => "app.rb:1", "claim" => "Greeting entrypoint"}]}]},
         "test_plan" => {"coverage" => CLAUSES.map { |id| {"outcome_id" => id, "status" => "planned", "planned_node" => "VERIFY", "strategy" => "Run greeting check and lint"} }}}
      end

      def builds
        [{"output" => {"questions" => [], "summary" => "Initial greeting draft"}, "writes" => {"app.rb" => "puts 'greeting'\n"}},
         {"output" => {"questions" => [], "summary" => "Make greeting polite"}, "writes" => {"app.rb" => "puts 'greeting, please'\n"}}]
      end

      def audit
        {"questions" => [], "clauses" => CLAUSES.map { |id| {"clause_id" => id, "verdict" => "met", "evidence" => [{"ref" => "app.rb:1", "note" => "Checks and lint passed"}]} },
         "missed" => [], "screens" => []}
      end

      def pr_body
        {"questions" => [], "title" => "Emit polite greeting", "body" => "## Description\nUpdates greeting.\n\n## Notes\nChecks and lint passed."}
      end
    end
  end
end
