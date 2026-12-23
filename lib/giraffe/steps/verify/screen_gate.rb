# frozen_string_literal: true

require_relative "../../screen_checks"
require_relative "screen_cache"
require_relative "screen_scope"

module Giraffe
  module Steps
    class Verify
      class ScreenGate
        MISSING = "This ticket changes what people see and its screen checks left no screenshot"
        Result = Data.define(:checks, :screenshots, :rejection, :provenance)

        def initialize(context)
          @context = context
          @cache = ScreenCache.new(context.run)
          @scope = ScreenScope.new(context)
        end

        def check(candidate)
          commands = run.config["screen_checks"].to_a
          return check_human_look(candidate) if commands.empty?
          reuse_checks(candidate) || run_checks(candidate, commands: commands)
        end

        def record_passed(candidate, checks:, screenshots:)
          return if run.config["screen_checks"].to_a.empty? || checks.empty?
          clean = checks.map { |row| row.except("reused_from_sha", "skipped_reason") }
          cache.store(candidate, mode: "screen_checks", checks: clean, screenshots: screenshots)
        end

        def record_human_look_passed(candidate)
          return unless run.config["screen_checks"].to_a.empty? && ui_ticket? && !scope.untouched?(candidate)
          cache.store(candidate, mode: "human_look")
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

        attr_reader :context, :cache, :scope

        def run = context.run
        def ui_ticket? = context.runtime.fetch("ui", nil) || context.artifact("triage_brief")["ui"]

        def check_human_look(candidate)
          return unless ui_ticket?
          return look_not_needed(candidate) if scope.untouched?(candidate)
          cached = cached_for(candidate, mode: "human_look")
          return Result.new(checks: [], screenshots: [], rejection: nil, provenance: cache.provenance(cached["candidate_sha"])) if cached
          ask_a_person_to_look(candidate)
        end

        def look_not_needed(candidate)
          provenance = scope.provenance(candidate)
          context.run.coordinator.partial(context.node, attempt_id: context.attempt, note: "Screen look skipped · #{provenance['skipped_reason']}")
          Result.new(checks: [], screenshots: [], rejection: nil, provenance: provenance)
        end

        def reuse_checks(candidate)
          cached = cached_for(candidate, mode: "screen_checks")
          return unless cached
          prov = cache.provenance(cached["candidate_sha"])
          Result.new(checks: cached["checks"].map { |row| row.merge(prov) }, screenshots: cached["screenshots"], rejection: nil, provenance: prov)
        end

        def cached_for(candidate, mode:)
          cached = cache.fetch(candidate, git: context.git, worktree: context.worktree)
          cached if cached && cached["mode"] == mode
        end

        def run_checks(candidate, commands:)
          checks, screenshots = checks_for(candidate, commands: commands)
          Result.new(checks: checks, screenshots: screenshots, rejection: check_rejection(checks, screenshots: screenshots), provenance: nil)
        end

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
          return if run.state["answers"].key?(id)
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
