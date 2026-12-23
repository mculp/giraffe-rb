# frozen_string_literal: true

module Giraffe
  class Checks
    # Parses numeric summaries (runs, failures, errors, skips) from non-Minitest runners after stripping ANSI codes.
    module RunnerSummaries
      ANSI = /\e\[[0-9;?]*[ -\/]*[@-~]/
      KEYS = %w[runs failures errors skips].freeze
      RSPEC = /^(\d+) examples?, (\d+) failures?(?:, (\d+) pending)?(?:, (\d+) errors? occurred outside of examples)?[ \t]*$/
      NODE_LINE = /^(ℹ|#) (tests|suites|pass|fail|cancelled|skipped|todo|duration_ms) (\d+(?:\.\d+)?)[ \t]*$/
      NODE_SIBLINGS = %w[pass fail cancelled skipped todo].freeze
      NODE_ASSERTION = /\b(?:AssertionError|ERR_ASSERTION)\b/
      NODE_HOOK_FAILURE = /failureType:\s*'hookFailed'|at (?:TestHook|Suite\.runHook)\b/
      NODE_DIAGNOSTIC = /^(?:[ \t]*not ok \d+\b|test at \S)/
      JEST_TESTS = /^Tests:[ \t]+((?:\d+ (?:failed|skipped|pending|todo|passed), )*\d+ total)[ \t]*$/
      VITEST_TESTS = /^[ \t]*Tests[ \t]{2,}(\d+ (?:failed|skipped|pending|todo|passed)(?: \| \d+ (?:failed|skipped|pending|todo|passed))*) \((\d+)\)[ \t]*$/
      PYTEST_ITEM = /\d+ (?:passed|failed|errors?|skipped|xfailed|xpassed|warnings?|deselected|reruns?)/
      PYTEST_SUMMARY = /^(?:=+ )?(no tests ran|#{PYTEST_ITEM.source}(?:, #{PYTEST_ITEM.source})*) in \d+(?:\.\d+)?s(?: \(\d+:\d+:\d+\))?(?: =+)?[ \t]*$/
      PYTEST_OUTCOMES = %w[passed failed error errors skipped xfailed xpassed deselected].freeze
      PYTEST_ZERO = /^collected 0 items((?: \/ \d+ (?:errors?|skipped|deselected|selected))*)[ \t]*$/
      PYTHON_BLOCK = /^Ran (\d+) tests? in \d+(?:\.\d+)?s(?:\n+(?:OK|FAILED)(?: ?\(([^)\n]+)\))?)?[ \t]*$/
      PYTHON_RAN = /^Ran \d+ tests? in \d+(?:\.\d+)?s[ \t]*$/
      PARSERS = %i[node_test jest_vitest rspec pytest python_unittest].freeze

      def self.clean(text) = text.gsub(ANSI, "").gsub(/\r\n?/, "\n")

      def self.read(text)
        PARSERS.each do |parser|
          counts = send(parser, text)
          return counts unless counts.empty?
        end
        {}
      end

      def self.python_unittest(text)
        sum(text.scan(PYTHON_BLOCK).map { |runs, outcome| python_row(runs: runs, outcome: outcome.to_s) })
      end

      def self.python_unittest?(text) = text.match?(PYTHON_RAN)

      def self.rspec(text)
        sum(text.scan(RSPEC).map { |ex, fail_n, pend, err| row(runs: ex, failures: fail_n, errors: err, skips: pend) })
      end

      def self.node_test(text)
        counts = sum(node_blocks(text).filter_map { |counters| node_row(counters) })
        return counts if counts.empty? || !counts["failures"].positive? || node_assertion_failure?(text)
        counts.merge("assertion_failure" => false)
      end

      def self.node_assertion_failure?(text)
        text.each_line.slice_before(NODE_DIAGNOSTIC).any? { |lines| diagnostic_assertion?(lines.join) }
      end

      def self.diagnostic_assertion?(block) = block.match?(NODE_ASSERTION) && !block.match?(NODE_HOOK_FAILURE)

      def self.jest_vitest(text)
        jest = text.scan(JEST_TESTS).map { |(body)| js_row(tokens(body)) }
        vitest = text.scan(VITEST_TESTS).map { |body, total| js_row(tokens(body).merge("total" => total.to_i)) }
        sum(jest + vitest)
      end

      def self.pytest(text)
        entries = pytest_entries(text)
        return sum(entries) unless entries.empty?
        sum(text.scan(PYTEST_ZERO).map { |(tail)| pytest_zero_row(tail) })
      end

      def self.node_blocks(text)
        matches = text.each_line.map { |line| line.match(NODE_LINE) }
        matches.slice_when { |left, right| !same_node_block?(left: left, right: right) }.filter_map { |group| node_counters(group) }
      end

      def self.same_node_block?(left:, right:) = left && right && left[1] == right[1] && left[2] != "duration_ms"

      def self.node_counters(group)
        return unless group.first
        group.each_with_object({}) { |match, acc| acc[match[2]] = match[3].to_i if match[3].match?(/\A\d+\z/) }
      end

      def self.node_row(counters)
        return unless counters.key?("tests") && counters.keys.intersect?(NODE_SIBLINGS)
        row(runs: counters["tests"], failures: counters["fail"], errors: counters["cancelled"],
            skips: counters["skipped"].to_i + counters["todo"].to_i)
      end

      def self.js_row(counts)
        row(runs: counts["total"], failures: counts["failed"],
            skips: counts["skipped"].to_i + counts["pending"].to_i + counts["todo"].to_i)
      end

      def self.pytest_entries(text) = text.each_line.filter_map { |line| pytest_line_row(line.rstrip) }

      def self.pytest_line_row(line)
        match = line.match(PYTEST_SUMMARY)
        return unless match && line.start_with?("=") == line.end_with?("=")
        pytest_row(match[1])
      end

      def self.pytest_row(body)
        return row if body == "no tests ran"
        counts = tokens(body)
        return unless counts.keys.intersect?(PYTEST_OUTCOMES)
        row(runs: %w[passed failed skipped xfailed xpassed].sum { |key| counts[key].to_i },
            failures: counts["failed"], errors: counts["error"].to_i + counts["errors"].to_i, skips: counts["skipped"])
      end

      def self.pytest_zero_row(tail) = row(errors: tail[/(\d+) errors?/, 1].to_i, skips: tail[/(\d+) skipped/, 1].to_i)

      def self.python_row(runs:, outcome:)
        row(runs: runs, failures: outcome[/failures=(\d+)/, 1],
            errors: outcome[/errors=(\d+)/, 1], skips: outcome[/skipped=(\d+)/, 1])
      end

      def self.tokens(body)
        body.scan(/(\d+) ([a-z]+)/).each_with_object({}) { |(num, label), acc| acc[label] = acc.fetch(label, 0) + num.to_i }
      end

      def self.row(runs: 0, failures: 0, errors: 0, skips: 0)
        KEYS.zip([runs, failures, errors, skips].map(&:to_i)).to_h
      end

      def self.sum(rows) = rows.empty? ? {} : KEYS.to_h { |key| [key, rows.sum { |entry| entry[key] }] }

      private_class_method :rspec, :node_test, :node_assertion_failure?, :diagnostic_assertion?, :jest_vitest, :pytest, :node_blocks, :same_node_block?,
                           :node_counters, :node_row, :js_row, :pytest_entries, :pytest_line_row,
                           :pytest_row, :pytest_zero_row, :python_row, :tokens, :row, :sum
    end
  end
end
