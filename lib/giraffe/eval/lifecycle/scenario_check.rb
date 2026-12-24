# frozen_string_literal: true

require "fileutils"
require_relative "chrome/desk"
require_relative "examiner"
require_relative "scenario"
require_relative "stage"

module Giraffe
  module Eval
    module Lifecycle
      # Checks a scenario without a model: its draft has to trip exactly the traps it names, its solution has to clear them
      # all, and the shop as it is has to fail the acceptance tests. Then a trial that passes means something.
      class ScenarioCheck
        GATES = %w[ci acceptance old_tests browser own_browser covered pictures findings].freeze
        # What only a ticket about a page has to show.
        PAGE = %w[own_browser covered].freeze

        def initialize(sandbox:)
          @sandbox = sandbox
        end

        def call(scenario)
          Stage.open(scenario) { |stage| Chrome::Desk.new(stage.desk).serve { check(scenario, stage: stage) } }
        end

        private

        attr_reader :sandbox

        def check(scenario, stage:)
          before = failures(scenario, stage: stage, sha: stage.base)
          steps = scenario.steps.to_h { |directory| [File.basename(directory), commit(scenario, stage: stage, files: directory)] }
          row(scenario, before: before, steps: steps)
        end

        # Only a draft can be left out, by a ticket where nothing goes wrong.
        def row(scenario, before:, steps:)
          expected = {"draft" => scenario.draft_fails.sort, "solution" => []}.slice(*steps.keys, "solution")
          {"scenario" => scenario.id, "base_fails" => before, **steps.transform_keys { |name| "#{name}_fails" },
           "verified" => before.intersect?(%w[acceptance browser]) && steps.transform_values(&:sort) == expected}
        end

        def commit(scenario, stage:, files:)
          FileUtils.cp_r("#{files}/.", stage.repo)
          stage.git("add", "-A")
          stage.git("commit", "-q", "-m", File.basename(files))
          stage.git("push", "-q", "origin", "HEAD:refs/heads/#{File.basename(files)}")
          failures(scenario, stage: stage, sha: stage.git("rev-parse", "HEAD").strip)
        end

        def failures(scenario, stage:, sha:)
          Examiner.open(scenario, origin: stage.origin, sha: sha, checks: Examiner.checks(sandbox, env: stage.env)) do |examiner|
            GATES.reject { |gate| holds?(gate, scenario: scenario, examiner: examiner) }
          end
        end

        def holds?(gate, scenario:, examiner:)
          return true if PAGE.include?(gate) && !scenario.ui?
          return scenario.jobs.all? { |name| examiner.job(name).passed } if gate == "ci"
          return (examiner.findings.map { |finding| finding["rule"] } - scenario.wrong_findings).empty? if gate == "findings"
          return examiner.covered? if gate == "covered"
          examiner.public_send(gate).passed
        end
      end
    end
  end
end
