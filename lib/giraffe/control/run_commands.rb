# frozen_string_literal: true

module Giraffe
  class Control
    # The same rules drive buttons and admission. The controller rechecks
    # revisions under the real writer lock. A UI snapshot is never a lease.
    class RunCommands
      COMMANDS = %w[answer approve resume cancel sync].freeze

      def initialize(config)
        @config = config
      end

      def available(run, snapshot)
        return [] unless compatible?(run)
        busy = writing?(run)
        actions = busy || @config["store"] == "local" ? [] : ["sync"]
        return actions if done?(run, snapshot) || run.cancel_requested?
        actions + ["cancel"] + (busy ? [] : [interaction(run.state["questions"])])
      end

      def change(input)
        validate(input)
        run = lookup(input["id"])
        command = input.fetch("action")
        controller = Controller.new(background: command == "resume", request_id: input["request_id"], expected_revision: input["revision"])
        dispatch(controller, run, command, input)
      end

      private

      def interaction(questions)
        return "resume" if questions.empty?
        questions.first["kind"] == "approval" ? "approve" : "answer"
      end

      def validate(input)
        raise Refusal, "invalid" unless COMMANDS.include?(input["action"])
        raise Refusal, "invalid" unless %w[id request_id].all? { |key| PrGraph::EventLog::UUID.match?(input[key].to_s) }
        raise Refusal, "invalid" unless input["revision"].is_a?(Integer) && input["revision"].positive?
        validate_answer(input) if %w[answer approve].include?(input["action"])
      end

      def validate_answer(input)
        answer = input["answer"]
        raise Refusal, "invalid" unless input["question_id"].is_a?(String)
        return if input["action"] == "approve"
        raise Refusal, "invalid" unless answer.is_a?(String) && answer.bytesize <= 16_384 && !answer.strip.empty?
        raise Refusal, "sensitive" if PrGraph::ContentScan.violation(answer, answer)
      end

      # A run can have a restored folder name. Resolve it by journal identity
      # before opening its backend or allowing a write.
      def lookup(id)
        catalog = Observer::Catalog.new(@config["runs_dir"])
        catalog.rows
        run = catalog.open(id)
        raise Refusal, "project" unless compatible?(run)
        Run.load(run.path)
      end

      def compatible?(run)
        saved = run.state.fetch("config")
        ignored = %w[base workflow_snapshot workflow]
        return false if @config["dry_run"] || saved.except(*ignored) != @config.data.except(*ignored)
        saved["base"] == @config["base"] || PrGraph::EventLog::GIT_SHA.match?(saved["base"].to_s)
      end

      def done?(run, snapshot)
        snapshot["terminal"] || %w[planned verified draft_pr cancelled].include?(run.state["status"]) ||
          snapshot.fetch("nodes").any? { |n| n["id"] == "PUBLISH" && n["status"] == "completed" }
      end

      def writing?(run)
        path = File.join(run.directory, "harness.lock")
        return false unless File.exist?(path)
        File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) { |file| !file.flock(File::LOCK_SH | File::LOCK_NB) }
      end

      def dispatch(controller, run, command, input)
        args = %w[approve answer].include?(command) ? input.values_at("question_id", "answer").compact : []
        controller.change(run, command, args) { admit(run, command, input) }
        {"status" => "accepted", "run_id" => run.id, "request_id" => input["request_id"]}
      end

      def admit(run, command, input)
        run.reload!.expect!(input["revision"])
        graph = GraphView.new(run).snapshot(run.coordinator.recorded_view)
        raise Refusal, "unavailable" unless available(run, graph).include?(command)
      end
    end
  end
end
