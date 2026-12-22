# frozen_string_literal: true

require_relative "../../../scripts/content_scan"
require_relative "../sandbox/tool_env"
require_relative "failure_windows"

module Giraffe
  class Checks
    # Bounds check output to LIMIT bytes, redacting secrets before slicing, preserving valid UTF-8, and keeping early
    # failing assertion windows alongside the trailing summary when a check exits nonzero.
    class Excerpt
      LIMIT = 12_000
      TAIL_RESERVE = 3_000
      OMITTED = "... [output omitted] ...\n"

      def self.redact(output)
        text = output.to_s.scrub
        libs = ENV["RUBYLIB"].to_s
        text = text.gsub(libs, "$GIRAFFE_RUBYLIB") if libs.start_with?("/")
        PrGraph::ContentScan.redact(text.gsub(Sandbox::ToolEnv::ROOT, "$GIRAFFE_ROOT").gsub(RbConfig.ruby, "$GIRAFFE_RUBY"))
      end

      def initialize(output, exit_code:, limit: LIMIT)
        @text = self.class.redact(output)
        @exit_code, @limit = exit_code, limit
      end

      def to_s
        return text if text.bytesize <= limit
        return tail(text, max: limit) if exit_code.zero?

        failing_excerpt
      end

      private

      attr_reader :text, :exit_code, :limit

      def tail_reserve = [limit / 4, TAIL_RESERVE].min
      def failure_budget = [limit - tail_reserve - OMITTED.bytesize - 1, 0].max

      def failing_excerpt
        windows = FailureWindows.new(text, limit: limit, tail_reserve: tail_reserve)
        return stitch_windows(windows) if windows.early_failure?
        return tail(text, max: limit) if FailureWindows.any?(text)

        unrecognized_excerpt
      end

      def unrecognized_excerpt
        leading = head(text, max: failure_budget)
        return tail(text, max: limit) if leading.empty?

        join_with_tail(leading: leading, trailing: text)
      end

      def stitch_windows(windows)
        failures, last_line, contiguous = pack_blocks(windows.blocks)
        return tail(text, max: limit) if failures.empty?

        rest = windows.tail_after(last_line)
        return failures + rest if contiguous && rest.bytesize <= limit - failures.bytesize

        join_with_tail(leading: failures, trailing: rest.empty? ? text : rest)
      end

      def pack_blocks(blocks)
        state = {out: +"", last_line: -1, complete: true}
        blocks.each { |snippet, end_line| break unless add_block!(state: state, snippet: snippet, end_line: end_line) }
        state.values_at(:out, :last_line, :complete)
      end

      def add_block!(state:, snippet:, end_line:)
        sep = state[:out].empty? ? "" : marker(state[:out])
        chunk = head(snippet, max: failure_budget - state[:out].bytesize - sep.bytesize)
        return state[:complete] = false if chunk.empty?

        record_block!(state: state, piece: sep + chunk, end_line: end_line, fit: snippet.bytesize <= chunk.bytesize)
      end

      def record_block!(state:, piece:, end_line:, fit:)
        state[:out] << piece
        state[:last_line] = end_line
        fit || (state[:complete] = false)
      end

      def join_with_tail(leading:, trailing:)
        gap = marker(leading)
        remaining = limit - leading.bytesize - gap.bytesize
        return head(leading, max: limit) if remaining <= 0

        leading + gap + tail(trailing, max: remaining)
      end

      def marker(content) = content.end_with?("\n") ? OMITTED : "\n#{OMITTED}"

      # Slices after valid-UTF-8 scrubbing so dropping partial boundary bytes keeps encoding valid and stays <= max.
      def head(content, max:)
        return "" if max <= 0

        content.bytesize <= max ? content : content.byteslice(0, max).scrub("")
      end

      def tail(content, max:)
        return "" if max <= 0

        content.bytesize <= max ? content : content.byteslice(-max, max).scrub("")
      end
    end
  end
end
