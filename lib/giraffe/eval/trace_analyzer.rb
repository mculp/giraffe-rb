# frozen_string_literal: true

require_relative "../run"

module Giraffe
  module Eval
    # Reads chronological process evidence from either a Vanilla JSONL trace or a Giraffe run journal.
    class TraceAnalyzer
      PROD_PATH = %r{\A(?:lib|scripts|bin)/}
      TEST_CMD = /\b(?:minitest|rake\s+test|bundle\s+exec\s+rake|test\.sh)\b|tests\/[A-Za-z0-9_\/]+_test\.rb\b|\bruby\s+-Ilib\b|\bruby\s+-e\b|\bbin\/giraffe\b/
      LINT_CMD = /\b(?:rubocop|sandi)\b/

      def self.from_vanilla(events) = new(events).summary
      def self.from_giraffe(journal_path) = new(giraffe_events(journal_path)).summary

      def self.giraffe_events(journal_path)
        return [] unless journal_path && File.file?(journal_path)
        ordered_giraffe_events(Run.load(journal_path))
      rescue StandardError
        []
      end

      def self.ordered_giraffe_events(run)
        outcomes = run.coordinator.snapshot.fetch("outcomes", {})
        label = giraffe_verify_label(run)
        run.events.filter_map { |event| translate_giraffe_event(event, outcomes: outcomes, verify_label: label) }
      end

      def self.giraffe_verify_label(run)
        commands = configured_check_commands(run.config)
        tags = ["verify"]
        tags << "rubocop" if commands.any? { |cmd| cmd.match?(/\brubocop\b/i) }
        tags << "sandi" if commands.any? { |cmd| cmd.match?(/\bsandi\b/i) }
        tags.join(" ")
      end

      def self.configured_check_commands(config)
        return [] unless config.is_a?(Hash)
        groups = [config["checks"], config["verify_checks"], config["lint"]].compact
        groups.flat_map { |item| item.is_a?(Array) ? item.map { |c| c.is_a?(Array) ? c.join(" ") : c.to_s } : [item.to_s] }
      end

      def self.translate_giraffe_event(event, outcomes:, verify_label:)
        return unless event.is_a?(Hash) && event["e"] == "node" && event["phase"] == "done"
        kinds = Array(outcomes[event["attempt_id"]]).map { |row| row["kind"].to_s }
        return reproduce_event(kinds) if event["node"] == "REPRODUCE"
        return {kind: :edit, paths: ["lib/giraffe_build"]} if event["node"] == "BUILD"
        verify_event(kinds, verify_label: verify_label) if event["node"] == "VERIFY"
      end

      def self.reproduce_event(kinds)
        return if kinds.include?("skip") || kinds.include?("skipped")
        {kind: :command, command: "reproduce", exit_code: 0}
      end

      def self.verify_event(kinds, verify_label:)
        ok = kinds.empty? ? false : kinds.none? { |k| %w[fail failed error blocked].include?(k) }
        {kind: :verify, command: verify_label, exit_code: ok ? 0 : 1}
      end
      private_class_method :ordered_giraffe_events, :giraffe_verify_label, :configured_check_commands,
                           :translate_giraffe_event, :reproduce_event, :verify_event

      def initialize(events) = @events = Array(events)

      def summary
        {reproduced_before_fix: reproduced_before_fix?,
         ran_tests_after_final_edit: ran_tests_after_final_edit?,
         ran_lint_or_style: ran_lint_or_style?}
      end

      private

      attr_reader :events

      def first_prod_edit_index
        events.index { |event| event[:kind] == :edit && Array(event[:paths]).any? { |p| PROD_PATH.match?(p.to_s) } }
      end

      def last_edit_index = events.rindex { |event| event[:kind] == :edit }

      def reproduced_before_fix?
        edit_idx = first_prod_edit_index
        edit_idx ? events[0...edit_idx].any? { |event| test_command?(event) } : false
      end

      def ran_tests_after_final_edit?
        edit_idx = last_edit_index
        edit_idx ? events[(edit_idx + 1)..].any? { |event| test_command?(event) && event[:exit_code] == 0 } : false
      end

      def ran_lint_or_style?
        edit_idx = last_edit_index
        edit_idx ? events[(edit_idx + 1)..].any? { |event| lint_command?(event) } : false
      end

      def test_command?(event)
        event[:kind] == :verify || (event[:kind] == :command && TEST_CMD.match?(event[:command].to_s))
      end

      def lint_command?(event)
        %i[verify command].include?(event[:kind]) && LINT_CMD.match?(event[:command].to_s)
      end
    end
  end
end
