# frozen_string_literal: true

require "optparse"

module PrGraph
  module Cli
    class CoordinateParser
      Parsed = Data.define(:command, :session, :positionals, :options)

      SPECS = {
        "start" => {args: 1, required: [], flags: [["--worktree PATH", "Exact git worktree path", :worktree, String],
                                                   ["--refresh", "Re-arm current CI-WATCH or BOT-FEEDBACK evidence", :refresh, nil]]},
        "partial" => {args: 2, required: %i[note], flags: [["--note TEXT", "Partial result summary", :note, String]]},
        "wake" => {args: 4, required: [], flags: [["--wake-id UUID", "Existing wake identity", :wake_id, String]]},
        "complete" => {args: 2, required: [], flags: [
          ["--findings N", "Non-blocking finding count", :findings, Integer],
          ["--pr N", "Published PR number", :pr, Integer],
          ["--candidate-sha SHA", "Published candidate SHA", :candidate_sha, String],
          ["--disposition FILE", "DONE outcome disposition JSON", :disposition_path, String],
          ["--cancel-live-wakes", "Cancel this attempt's live wakes as it closes", :cancel_live_wakes, nil]
        ]},
        "fail" => {args: 2, required: %i[reason failure_id revision], flags: [
          ["--reason TEXT", "Red-edge reason", :reason, String],
          ["--findings N", "Blocking finding count", :findings, Integer],
          ["--failure-id ID", "Stable failure identity", :failure_id, String],
          ["--revision REV", "Immutable source revision", :revision, String],
          ["--cancel-live-wakes", "Cancel this attempt's live wakes as it closes", :cancel_live_wakes, nil]
        ]},
        "supersede" => {args: 4, required: %i[reason], flags: [["--reason TEXT", "Why the duplicate is superseded", :reason, String]]},
        "reap-wakes" => {args: 0, required: %i[reason], flags: [["--reason TEXT", "Why the stranded wakes are being cancelled", :reason, String]]},
        "resume" => {args: 0, required: [], flags: [["--worktree PATH", "Exact git worktree path", :worktree, String],
                                                    ["--offline", "Skip optional external refresh", :offline, nil]]},
        "check" => {args: 0, required: [], flags: [["--worktree PATH", "Exact git worktree path", :worktree, String],
                                                   ["--offline", "Skip optional external refresh", :offline, nil]]},
        "resume-run" => {args: 0, required: [], flags: [["--worktree PATH", "Exact git worktree path", :worktree, String],
                                                        ["--offline", "Skip optional external refresh", :offline, nil]]},
        "check-run" => {args: 0, required: [], flags: [["--worktree PATH", "Exact git worktree path", :worktree, String],
                                                       ["--offline", "Skip optional external refresh", :offline, nil]]}
      }.freeze

      def self.parse(argv, &on_usage) = new(argv.dup, on_usage: on_usage).parse

      def initialize(argv, on_usage:)
        @argv = argv
        @on_usage = on_usage
      end

      def parse
        command, session = normalize(argv.shift), argv.shift
        spec = SPECS[command]
        usage! unless command && session && spec
        Parsed.new(command: command, session: session, positionals: take_positionals(spec.fetch(:args)), options: parse_options(spec))
      end

      private

      attr_reader :argv, :on_usage

      def normalize(command) = command == "finish" ? "complete" : command

      def take_positionals(count)
        usage! if argv.size < count
        argv.shift(count)
      end

      def parse_options(spec)
        options = {}
        build_parser(options, definitions: spec.fetch(:flags)).parse!(argv)
        usage! if argv.any? || spec.fetch(:required).any? { |key| options[key].to_s.empty? }
        options
      end

      def build_parser(options, definitions:)
        OptionParser.new { |parser| definitions.each { |definition| register_flag(parser, definition: definition, into: options) } }
      end

      def register_flag(parser, definition:, into:)
        flag, desc, key, type = definition
        args = type ? [flag, type, desc] : [flag, desc]
        parser.on(*args) { |value| into[key] = value }
      end

      def usage! = on_usage.call
    end
  end
end
