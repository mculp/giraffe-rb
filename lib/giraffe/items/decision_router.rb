# frozen_string_literal: true

require "securerandom"
require_relative "../control/run_commands"
require_relative "projection"

module Giraffe
  module Items
    # Routes Orca Needs-you decisions safely through Giraffe Control while enforcing candidate and revision binding.
    class DecisionRouter
      QUESTION_CHOICES = %w[approve request_changes answer].freeze
      RECOVERY_CHOICES = %w[keep_edits discard_edits extra_turns].freeze
      CHOICES = (QUESTION_CHOICES + RECOVERY_CHOICES).freeze

      def initialize(config)
        @config = config
      end

      def call(input)
        validate_input!(input)
        snapshot = live_snapshot(input.fetch("run_id"))
        verify_binding!(input, snapshot: snapshot)
        resumed = execute_decision(input)
        response(input, resumed: resumed)
      end

      private

      attr_reader :config

      def validate_input!(input)
        raise Control::Refusal, "invalid" unless input.is_a?(Hash) && CHOICES.include?(input["choice"])
        raise Control::Refusal, "invalid" unless valid_ids?(input) && valid_revision?(input["expected_revision"])
        validate_actor!(input["actor"])
      end

      def valid_ids?(input)
        %w[run_id request_id].all? { |key| PrGraph::EventLog::UUID.match?(input[key].to_s) }
      end

      def valid_revision?(value) = value.is_a?(Integer) && value.positive?

      def validate_actor!(actor)
        return if actor.nil? || (actor.is_a?(String) && actor.match?(Control::RunInput::ACTOR))
        raise Control::Refusal, "invalid"
      end

      def live_snapshot(run_id)
        Observer.new(config["runs_dir"]).read(run_id).fetch("run")
      rescue Error
        raise Control::Refusal, "unavailable"
      end

      def verify_binding!(input, snapshot:)
        raise Control::Refusal, "stale_revision" unless snapshot.fetch("revision") == input.fetch("expected_revision")
        return unless QUESTION_CHOICES.include?(input.fetch("choice"))
        question = find_question!(input, snapshot: snapshot)
        verify_choice!(input.fetch("choice"), question: question)
        verify_evidence_binding!(input, question: question)
      end

      def find_question!(input, snapshot:)
        question = Array(snapshot["questions"]).find { |q| q["id"] == input["question_id"] }
        raise Control::Refusal, "stale_question" unless question
        return question if input["node_id"].nil? || question["node_id"].nil? || question["node_id"] == input["node_id"]
        raise Control::Refusal, "stale_question"
      end

      def verify_choice!(choice, question:)
        if question["kind"] == "approval"
          raise Control::Refusal, "approval_requires_explicit_choice" if choice == "answer"
        elsif %w[approve request_changes].include?(choice)
          raise Control::Refusal, "invalid_choice"
        end
      end

      def verify_evidence_binding!(input, question:)
        if [question["candidate_sha"], input["expected_candidate_sha"]].any?
          raise Control::Refusal, "stale_candidate" unless question["candidate_sha"] == input["expected_candidate_sha"]
        end
        return unless [question["verification_sha256"], input["expected_verification_sha256"]].any?
        raise Control::Refusal, "stale_verification" unless question["verification_sha256"] == input["expected_verification_sha256"]
      end

      def execute_decision(input)
        return resume_recovery(input) if RECOVERY_CHOICES.include?(input.fetch("choice"))
        Control::RunCommands.new(config).change(control_payload(input))
        return false unless input["resume"] == true && %w[approve answer].include?(input.fetch("choice"))
        resume_foreground(input)
      end

      def control_payload(input)
        base = {"action" => input.fetch("choice"), "id" => input.fetch("run_id"), "revision" => input.fetch("expected_revision"),
                "request_id" => input.fetch("request_id"), "question_id" => input.fetch("question_id"), "actor" => input["actor"]}
        return base.merge("answer" => input["note"]).compact if input["choice"] == "answer"
        input["choice"] == "request_changes" ? base.merge("note" => input["note"]).compact : base.compact
      end

      def resume_recovery(input)
        opts = recovery_flags(input)
        run = load_run(input.fetch("run_id"))
        Controller.new(opts.merge(background: false, expected_revision: input.fetch("expected_revision"),
                                  actor: input["actor"], request_id: input.fetch("request_id"))).change(run, command: "resume", args: [])
        true
      end

      def recovery_flags(input)
        return {keep_edits: true} if input["choice"] == "keep_edits"
        return {discard_edits: true} if input["choice"] == "discard_edits"
        {extra_turns: Integer(input.fetch("extra_turns", 10))}
      end

      def resume_foreground(input)
        run = load_run(input.fetch("run_id"))
        Controller.new(background: false, expected_revision: run.state.fetch("revision"),
                       actor: input["actor"], request_id: SecureRandom.uuid).change(run, command: "resume", args: [])
        true
      end

      def load_run(run_id)
        catalog = Observer::Catalog.new(config["runs_dir"])
        catalog.rows
        Run.load(catalog.open(run_id).path)
      end

      def response(input, resumed:)
        fresh = Projection.new(config["runs_dir"], config: config).call(input.fetch("run_id"))
        {"ok" => true, "action" => input.fetch("choice"), "resumed" => resumed,
         "run_id" => input.fetch("run_id"), "revision" => fresh.fetch("revision"), "projection" => fresh}
      end
    end
  end
end
