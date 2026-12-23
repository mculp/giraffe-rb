# frozen_string_literal: true

require_relative "giraffe_trace"

module Giraffe
  module Eval
    # Reads chronological process evidence from either a Vanilla JSONL trace or a Giraffe run journal.
    class TraceAnalyzer
      PROD_PATH = %r{\A(?:lib|scripts|bin)/}
      PREFIX = %r{\A(?:env\s+(?:-u\s+\S+\s+)*)?(?:\S+=\S+\s+)*(?:bundle\s+exec\s+)?(?:/\S+/(?=ruby\s))?}
      RUBY_OPT = /(?:-(?:[IrW]\S*|[wv])\s+)*/
      INLINE_RUBY = /#{PREFIX}ruby\s+#{RUBY_OPT}-e\b/
      TEST_CMD = %r{#{PREFIX}(?:(?:ba)?sh\s+\.?/?bin/test\b|\.?/?bin/test\b|rake\s+test\b|minitest\b|sh\s+\S*test\.sh\b|ruby\s+#{RUBY_OPT}(?:\.?/?tests/[A-Za-z0-9_/]+_test\.rb\b|\.?/?scripts/run_minitest\.rb\b|-Ilib\s+-Itests\b))}
      CLI_PROBE = %r{#{PREFIX}(?:ruby\s+#{RUBY_OPT})?\.?/?bin/giraffe\b}
      PROBE_BODY = %r{\b(?:assert\w*|abort|raise|exit|fail|flunk)\b|(?:Giraffe|PrGraph)::|-r(?:giraffe|pr_graph)/|require\s+["'](?:giraffe|pr_graph)/}
      LINT_CMD = /\b(?:rubocop|sandi)\b/
      RUNS = %i[command check].freeze
      # What a shell or launcher exits with when the command itself never ran.
      NOT_RUN = [126, 127].freeze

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
        cmd = event[:command].to_s
        return false unless event[:kind] == :command && event[:exit_code].is_a?(Integer) && event[:exit_code] != 0
        return true if CLI_PROBE.match?(cmd)
        INLINE_RUBY.match?(cmd) && PROBE_BODY.match?(cmd)
      end

      def test_command?(event)
        return true if event[:kind] == :verify
        RUNS.include?(event[:kind]) && (TEST_CMD.match?(event[:command].to_s) || event[:test_output] == true)
      end

      def lint_command?(event)
        [:verify, *RUNS].include?(event[:kind]) && !NOT_RUN.include?(event[:exit_code]) && LINT_CMD.match?(event[:command].to_s)
      end
    end
  end
end
