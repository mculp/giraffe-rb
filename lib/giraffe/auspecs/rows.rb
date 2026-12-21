# frozen_string_literal: true

require_relative "../safe_path"
require_relative "../workflows/selection"
require_relative "fallback"

module Giraffe
  module Auspecs
    # Turns selected checks into the path and reason rows a linked test node accepts. Checks that share a file become
    # one row, because a selection may name each path once.
    class Rows
      LIMIT = Workflows::Selection::MAX_TESTS
      REASON_CHARS = 300
      # What needs no quoting in a shell, should a test runner build a command line from it.
      PLAIN = %r{\A[\p{L}\p{N}_@%+=:,./-]+\z}

      def initialize(checks, root:)
        @checks, @safe_path = checks, SafePath.new(root)
      end

      def to_a
        grouped = checks.group_by { |check| check["path"] }
        raise Fallback.build("selection_too_large", detail: "#{grouped.size} paths, at most #{LIMIT}") if grouped.size > LIMIT
        grouped.map { |path, group| {"path" => verified(path), "reason" => reason(group)} }
      end

      private

      attr_reader :checks, :safe_path

      def verified(path)
        raise InvalidOutput, "unsafe characters" unless path.match?(PLAIN)
        path.tap { safe_path.file(path) }
      rescue InvalidOutput
        raise Fallback.build("selection_unsafe", detail: "not a plain test file inside the worktree: #{path.inspect}")
      end

      def reason(group)
        Text.line(group.flat_map { |check| check["reasons"] }.map { |cause| describe(cause) }.uniq.join("; "), limit: REASON_CHARS)
      end

      def describe(cause)
        via = Array(cause["via"])
        detail = "(#{cause['detail']})" if cause["detail"]
        chain = "via #{via.join(' -> ')}" if via.size > 1
        [cause["code"].tr("-", " "), cause["path"], detail, chain].compact.join(" ")
      end
    end
  end
end
