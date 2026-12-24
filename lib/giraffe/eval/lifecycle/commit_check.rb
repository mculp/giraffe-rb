# frozen_string_literal: true

module Giraffe
  module Eval
    module Lifecycle
      # What is true of the pushed commit: what CI, the ticket's own tests, a browser and the review bot say about it now.
      class CommitCheck
        def initialize(scenario, examiner:, changes:)
          @scenario, @examiner, @changes = scenario, examiner, changes
        end

        def problems = {"ci" => ci, "acceptance" => acceptance, "browser" => browser, "findings" => findings}

        private

        attr_reader :scenario, :examiner, :changes

        def ci = scenario.jobs.flat_map { |name| failure(examiner.job(name), what: "the #{name} check fails") }

        def acceptance
          failure(examiner.acceptance, what: "it does not do what the ticket asks") + failure(examiner.old_tests, what: "it breaks what worked before")
        end

        # A change that people can see is also held to the scenarios its pull request brings.
        def browser
          seen = failure(examiner.browser, what: "the ticket's page checks fail")
          return seen unless scenario.ui?
          seen + failure(examiner.own_browser, what: "the repository's browser scenarios fail") + uncovered
        end

        def uncovered
          changes.any? { |row| File.fnmatch?("browser/*.json", row["filename"]) } ? [] : ["it adds no browser scenario for what people can see"]
        end

        def findings
          rules = examiner.findings.map { |finding| finding.fetch("rule") } - scenario.wrong_findings
          rules.map { |rule| "what the bot reported as #{rule} still holds" }
        end

        def failure(result, what:) = result.passed ? [] : ["#{what}: #{result.reason}"]
      end
    end
  end
end
