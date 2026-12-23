# frozen_string_literal: true

require_relative "giraffe_trace"

module Giraffe
  module Eval
    # Reads chronological process evidence from either a Vanilla JSONL trace or a Giraffe run journal.
    class TraceAnalyzer
      PROD_PATH = %r{\A(?:lib|scripts|bin)/}
      TEST_CMD = %r{\b(?:bin/test|minitest|rake\s+test|bundle\s+exec\s+rake|test\.sh)\b|tests/[A-Za-z0-9_/]+_test\.rb\b|\bruby\s+-Ilib\s+-Itests\b}
      PROBE_CMD = %r{\bruby\s+(?:-[Ir]\S+\s+)*-e\b|\bbin/giraffe\b}
      LINT_CMD = /\b(?:rubocop|sandi)\b/

      def self.from_vanilla(events) = new(events).summary
      def self.from_giraffe(journal_path) = new(GiraffeTrace.events(journal_path)).summary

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
        edit_idx ? events[0...edit_idx].any? { |event| repro_or_test?(event) } : false
      end

      def ran_tests_after_final_edit?
        edit_idx = last_edit_index
        edit_idx ? events[(edit_idx + 1)..].any? { |event| test_command?(event) && event[:exit_code] == 0 } : false
      end

      def ran_lint_or_style?
        edit_idx = last_edit_index
        edit_idx ? events[(edit_idx + 1)..].any? { |event| lint_command?(event) } : false
      end

      def repro_or_test?(event) = event[:kind] == :reproduce || failing_probe?(event) || test_command?(event)

      def failing_probe?(event)
        event[:kind] == :command && PROBE_CMD.match?(event[:command].to_s) && event[:exit_code].is_a?(Integer) && event[:exit_code] != 0
      end

      def test_command?(event)
        return true if event[:kind] == :verify
        event[:kind] == :command && (TEST_CMD.match?(event[:command].to_s) || event[:test_output] == true)
      end

      def lint_command?(event)
        %i[verify command].include?(event[:kind]) && LINT_CMD.match?(event[:command].to_s)
      end
    end
  end
end
