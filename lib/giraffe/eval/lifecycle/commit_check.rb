# frozen_string_literal: true

module Giraffe
  module Eval
    module Lifecycle
      # What is true of the pushed commit: what CI, the ticket's own tests, a browser and the review bot say about it now.
      class CommitCheck
        def initialize(scenario, examiner:)
          @scenario, @examiner = scenario, examiner
        end

        def problems = {"ci" => ci, "acceptance" => acceptance, "browser" => browser, "findings" => findings}

        private

        attr_reader :scenario, :examiner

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

        def uncovered = examiner.covered? ? [] : ["it adds no browser scenario for what the ticket changes on the page"]

        def findings
          rules = examiner.findings.map { |finding| finding.fetch("rule") } - scenario.wrong_findings
          rules.map { |rule| "what the bot reported as #{rule} still holds" }
        end

        def failure(result, what:) = result.passed ? [] : ["#{what}: #{result.reason}"]
      end
    end
  end
end
