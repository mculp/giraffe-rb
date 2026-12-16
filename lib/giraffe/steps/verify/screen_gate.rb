# frozen_string_literal: true

require_relative "../../screen_checks"

module Giraffe
  module Steps
    class Verify
      class ScreenGate
        MISSING = "This ticket changes what people see and its screen checks left no screenshot"
        Result = Data.define(:checks, :screenshots, :rejection)

        def initialize(context) = @context = context

        def check(candidate)
          commands = run.config["screen_checks"].to_a
          return ask_a_person_to_look(candidate) if commands.empty?
          checks, screenshots = checks_for(candidate, commands: commands)
          Result.new(checks: checks, screenshots: screenshots, rejection: check_rejection(checks, screenshots: screenshots))
        end

        def rulings(output, shots:)
          rows = output.fetch("screens")
          names = shots.map { |shot| shot["name"] }
          raise InvalidOutput, "screens must rule once on each screenshot, by name: #{names.join(', ')}" unless rows.map { |row| row["name"] }.sort == names.sort
          rows
        end

        def rejection(rows)
          broken = rows.select { |row| row["verdict"] == "broken" }
          return if broken.empty?
          "Screens look broken: #{broken.map { |row| "#{row['name']}: #{row['note']}" }.join(' ')}"
        end

        private

        attr_reader :context

        def run = context.run
        def ui_ticket? = context.runtime.fetch("ui", nil) || context.artifact("triage_brief")["ui"]

        def checks_for(candidate, commands:)
          checks = ScreenChecks.new(git: context.git, checks: context.checks, worktree: context.worktree, commands: commands)
          checks.run(candidate, keep_in: File.join(run.directory, "screenshots", context.attempt))
        end

        def check_rejection(checks, screenshots:)
          failed = checks.find { |result| !result["exit_code"].zero? }
          return "A screen check failed: #{Command.tail(failed['excerpt'])}" if failed
          MISSING if ui_ticket? && screenshots.empty?
        end

        # The operator's observation belongs to the exact candidate they saw.
        def ask_a_person_to_look(candidate)
          id = "look-#{candidate}"
          return if !ui_ticket? || run.state["answers"].key?(id)
          context.ask_a_person(id, text: look_request(candidate))
        end

        def look_request(candidate)
          "This ticket changes what people see, and no screen_checks are declared, so nothing in this run can see it. Please look at #{candidate} " \
            "on the narrowest screen this app supports, in each state the ticket adds at its longest, and say what you saw: anything cut off by the " \
            "screen's edge, overlapping or squeezed."
        end
      end
    end
  end
end
