# frozen_string_literal: true

require "fileutils"
require "json"
require_relative "gh/cli"
require_relative "scenario"

module Giraffe
  module Eval
    module Lifecycle
      # Stands in for the claude command in a rehearsal. It answers every step of a Giraffe run as a model would that makes
      # the scenario's mistakes once and gets everything else right. So what keeps a rehearsed pull request from being ready
      # is Giraffe or this bench, never a model, and finding that out costs nothing.
      class StandIn
        PROMPTS = File.expand_path("../../../../prompts", __dir__)
        REST = "constraint:rest"

        # +memory+ is a file that counts how often BUILD was asked.
        def initialize(scenario, state:, memory:)
          @scenario, @state, @memory = scenario, state, memory
        end

        def call(argv, input: $stdin, out: $stdout)
          return out.puts("2.1.312 (Claude Code)") if argv.include?("--version")
          @prompt = input.read
          out.puts JSON.generate("type" => "result", "subtype" => "success", "is_error" => false, "num_turns" => 1, "total_cost_usd" => 0.0,
                                 "structured_output" => {"output" => {"questions" => []}.merge(public_send(role))})
        end

        def triage
          {"summary" => ticket.fetch("title"), "ui" => scenario.ui?, "bug" => false,
           "outcome_register" => {"why" => ticket.fetch("title"), "actors" => [{"id" => "actor:shop", "situation" => "Uses the shop."}],
                                  "positive_postconditions" => criteria.map { |id, text| {"id" => id, "statement" => text} },
                                  "negative_face" => [{"id" => REST, "statement" => "Everything else stays as it is."}], "declared_gaps" => []}}
        end

        def plan
          step = {"id" => "change", "classification" => "CONFORM", "intent" => ticket.fetch("title"), "outcome_ids" => clauses,
                  "evidence" => [{"role" => "existing_pattern", "kind" => "codebase", "ref" => reference, "claim" => "What the change follows."}]}
          coverage = clauses.map { |id| {"outcome_id" => id, "status" => "planned", "planned_node" => "VERIFY", "strategy" => "The repository's tests pass."} }
          {"ui" => scenario.ui?, "implementation_plan" => {"steps" => [step]}, "test_plan" => {"coverage" => coverage, "scenarios" => browser_plan}.compact}
        end

        # The first version, then the right one for as long as something is still wrong.
        def build
          File.write(memory, "x", mode: "a")
          FileUtils.cp_r("#{version}/.", Dir.pwd)
          {"summary" => ticket.fetch("title")}
        end

        def review = {"summary" => "Nothing to change.", "findings" => []}

        def audit
          rows = clauses.map { |id| {"clause_id" => id, "verdict" => "met", "evidence" => [{"ref" => reference, "note" => "The repository's tests pass."}]} }
          screens = inputs.fetch("screenshots").map { |shot| {"name" => shot.fetch("name"), "verdict" => "fits", "note" => "Nothing is cut off."} }
          {"clauses" => rows, "missed" => [], "screens" => screens}
        end

        def pr_body = scenario.pull_request(version)

        def bot_feedback
          feedback = inputs.fetch("feedback").fetch("body")
          thread = state.read["threads"].find { |row| feedback.include?(headline(row)) }
          return {"decision" => "not_actionable", "reason" => "It asks for nothing."} unless thread
          return {"decision" => "declined", "reason" => "The ticket asks for what the code does."} if scenario.wrong_findings.include?(thread["rule"])
          inputs["repair_diff"] ? {"decision" => "fixed", "reason" => "The diff changes it."} : {"decision" => "finding", "reason" => "It still holds."}
        end

        private

        attr_reader :scenario, :state, :memory, :prompt

        def role = Dir[File.join(PROMPTS, "*.md")].find { |path| prompt.start_with?(File.read(path, encoding: Encoding::UTF_8)) }.then { |path| File.basename(path, ".md") }
        def inputs = JSON.parse(prompt.lines.last).fetch("inputs")
        def ticket = scenario.ticket
        def headline(thread) = thread.dig("comments", 0, "body").lines.first.strip
        def version = File.size?(memory).to_i < 2 ? scenario.steps.first : scenario.steps.last
        def clauses = [*criteria.keys, REST]

        # A clause may not say how something is done, as many criteria do, so it only names its criterion.
        def criteria
          (1..ticket.fetch("description").scan(/^- /).size).to_h { |number| ["outcome:criterion-#{number}", "The ticket's acceptance criterion #{number} holds."] }
        end

        # A plan that looks at everything the ticket asks for, when there is a review app to look at.
        def browser_plan
          return unless inputs["review_app"] && scenario.ui?
          scenario.browser_files.each_with_index.map { |path, index| planned(JSON.parse(File.read(path)), id: "B#{index + 1}") }
        end

        def planned(page, id:)
          steps = [{"open" => "web/index.html", "width" => page["width"]}, *page["steps"]].map { |step| JSON.generate(step) }
          {"id" => id, "name" => page["name"], "outcome_ids" => clauses.first(1), "steps" => steps, "expected" => "What the ticket asks for."}
        end

        def reference = "#{Dir['{bin,lib,web}/**/*'].find { |path| File.file?(path) }}:1"
      end
    end
  end
end
