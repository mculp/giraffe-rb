# frozen_string_literal: true

require_relative "../safe_path"
require_relative "verify/acceptance_audit"
require_relative "verify/checks_cache"
require_relative "verify/failure_identity"
require_relative "verify/mutation_proofs"
require_relative "verify/spec_audit"
require_relative "verify/spec_command"

module Giraffe
  module Steps
    module Verify
      def step_verify
        candidate = @git.head(worktree)
        @git.clean!(worktree)
        saved = attempted_artifact("verification")
        saved ? finish_verification(saved) : verify_candidate(candidate)
      end

      def verify_candidate(candidate)
        audit = AcceptanceAudit.new(@context)
        checks = ChecksCache.new(@run).fetch_or_run(candidate) { read_only_checks(@run.config["checks"] + @run.config["lint"]) }
        content = {"candidate_sha" => candidate, "checks" => checks}
        save_verification(content, rejection(content, candidate, audit), audit.required_outcomes)
      end

      def rejection(content, candidate, audit)
        return "Executable verification failed" unless content.fetch("checks").all? { |check| check["exit_code"].zero? }
        @git.read_only(worktree) { screen_rejection(content, candidate) || audit_candidate(content, candidate, audit) }
      end

      def save_verification(content, reason, covered)
        candidate = content.fetch("candidate_sha")
        content["failures"] = reason ? 1 : 0
        content["reason"] = reason
        put("verification", content: content, candidate: candidate, perspective: "automated_check", covered: covered)
        finish_verification(content)
      end

      def finish_verification(content)
        if content["failures"].positive?
          # Without the raw proofs: their outcomes are in spec_audit, and a proof per example can outgrow the state.
          checkpoint("verification_feedback", value: content.except("mutation_proofs").merge("answers_seen" => RunState.repair_input_count(@run.state)))
          # Per attempt: a fix batch can leave the candidate alone, and that red still counts toward the recurrence stop.
          failure = PrGraph::Coordinator::Failure.new(reason: content.fetch("reason"), failure_id: FailureIdentity.for(content), revision: "#{content.fetch('candidate_sha')}:#{@attempt}")
          @run.coordinator.fail(@node, attempt_id: @attempt, failure: failure)
        else
          finish
        end
      end

      # Fills in what the screen checks did and left, and returns why that rules the candidate out, or nil.
      def screen_rejection(content, candidate)
        commands = @run.config["screen_checks"].to_a
        return ask_a_person_to_look(candidate) if commands.empty?
        screen_checks = ScreenChecks.new(git: @git, checks: @checks, worktree: worktree, commands: commands)
        results, content["screenshots"] = screen_checks.run(candidate, keep_in: File.join(@run.directory, "screenshots", @attempt))
        content["checks"] += results
        failed = results.find { |result| !result["exit_code"].zero? }
        return "A screen check failed: #{Command.tail(failed['excerpt'])}" if failed
        "This ticket changes what people see and its screen checks left no screenshot" if ui_ticket? && content["screenshots"].empty?
      end

      # Nothing here can see a screen, so on a ticket people will see, someone looks before an audit is paid for.
      # By candidate: what they saw on one says nothing about the next.
      def ask_a_person_to_look(candidate)
        id = "look-#{candidate}"
        return if !ui_ticket? || @run.state["answers"].key?(id)
        ask_a_person(id, text: "This ticket changes what people see, and no screen_checks are declared, so nothing in this run can see it. Please look at #{candidate} " \
                         "on the narrowest screen this app supports, in each state the ticket adds at its longest, and say what you saw: anything cut off by the " \
                         "screen's edge, overlapping or squeezed.")
      end

      def ui_ticket? = runtime["ui"] || artifact("triage_brief")["ui"]

      # Fills in the audits and returns why the candidate does not pass them, or nil.
      def audit_candidate(content, candidate, audit)
        audit.call(content, candidate) { |output| content["screens"] = rulings(output, content["screenshots"].to_a) }
        # Before the spec audit, which is not worth paying for on a candidate that has to change.
        broken = content["screens"].select { |row| row["verdict"] == "broken" }
        return "Screens look broken: #{broken.map { |row| "#{row['name']}: #{row['note']}" }.join(' ')}" if broken.any?
        rejected = audit.rejection(content, candidate)
        return rejected if rejected
        content["spec_audit"], content["mutation_proofs"] = SpecAudit.new(@context, candidate).call
        content["regression"] = regression(candidate) if regression_spec_written?(candidate)
        contract_rejection(content)
      rescue BaselineFailed => error
        error.message
      end

      # A reproduced bug owes a regression spec the candidate adds or changes. Without one there is no run to
      # record, so the contract sends VERIFY red for BUILD to write it.
      def regression_spec_written?(candidate)
        report = artifact("repro_report")
        return false unless report["status"] == "reproduced"
        @git.call(worktree, "diff", "--name-only", "--diff-filter=AMR", base_sha, candidate).lines.map(&:strip).include?(report.fetch("rerun"))
      rescue Error
        false
      end

      # One for every picture: a suite can pass with a screen no one would ship, and only a look can say.
      def rulings(output, shots)
        rows = output.fetch("screens")
        names = shots.map { |shot| shot["name"] }
        raise InvalidOutput, "screens must rule once on each screenshot, by name: #{names.join(', ')}" unless rows.map { |row| row["name"] }.sort == names.sort
        rows
      end

      def contract_rejection(content)
        @run.coordinator.validate_verification!(content, worktree: worktree)
        nil
      rescue PrGraph::ContractError => error
        error.message
      end

      # Both sides run from a clean checkout, so missing generated files cannot pass for the bug being red.
      def regression(candidate)
        path = artifact("repro_report").fetch("rerun")
        source = File.binread(SafePath.new(worktree).file(path))
        spec_command = SpecCommand.new(@run.config["spec_command"])
        fixed = @git.at_commit(worktree, sha: candidate) { |tree| @checks.run(tree, commands: [spec_command.for(path)]).first }
        broken = @git.at_commit(worktree, sha: base_sha) do |tree|
          target = SafePath.new(tree).target(path)
          FileUtils.mkdir_p(File.dirname(target))
          File.binwrite(target, source)
          @checks.run(tree, commands: [spec_command.for(path)]).first
        end
        {"spec" => path, "base" => regression_result(base_sha, broken), "candidate" => regression_result(candidate, fixed)}
      end

      def regression_result(sha, result)
        excerpt = result["excerpt"].strip.empty? ? "exit #{result['exit_code']}" : result["excerpt"]
        outcome = !result["exit_code"].zero? ? "fail" : (Checks::TestSummary.skipped?(result) ? "untested" : "pass")
        {"sha" => sha, "result" => outcome, "excerpt" => excerpt}
      end
    end
  end
end
