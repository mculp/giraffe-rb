# frozen_string_literal: true

require "json"
require "open3"

module PrGraph
  module Cli
    # The registered "Sandi" workflow tool. Runs the repository's required Sandi check, exits 0 once reported,
    # and emits pass, counts, regressed, and excerpt on stdout.
    class SandiTool
      SANDI = %w[env RUBOCOP_CACHE_ROOT=.giraffe/cache RUBOCOP_OPTS=--cache\ false bundle exec sandi].freeze
      RUBOCOP = %w[env RUBOCOP_CACHE_ROOT=.giraffe/cache bundle exec rubocop --cache false --format json].freeze
      EXCERPT_BYTES = 2_000

      def self.call(argv) = new(argv.fetch(0, ".sandi-baseline.json")).call

      def initialize(baseline_path)
        @baseline_path = baseline_path
      end

      def call
        output, status = Open3.capture2e(*SANDI)
        now, before = current, baseline
        puts JSON.generate(report(now, before: before, output: output, passed: status.success?))
      end

      private

      attr_reader :baseline_path

      def report(now, before:, output:, passed:)
        excerpt = (summary_banner(now, before: before, passed: passed) + output.to_s).byteslice(0, EXCERPT_BYTES).to_s.scrub
        {"pass" => passed, "counts" => compare(now, before: before),
         "regressed" => passed ? [] : regressed(now, before: before, output: output), "excerpt" => excerpt}
      end

      def baseline
        counts = JSON.parse(File.read(baseline_path)).dig("offenses", "counts")
        counts.is_a?(Hash) ? counts : {}
      rescue Errno::ENOENT, JSON::ParserError
        {}
      end

      def metrics(file)
        rows = file["offenses"].select { |row| row["cop_name"].start_with?("Metrics/") }
        rows.group_by { |row| row["cop_name"].delete_prefix("Metrics/") }.transform_values(&:size)
      end

      def current
        output, = Open3.capture2(*RUBOCOP, err: File::NULL)
        counts = JSON.parse(output).fetch("files").to_h { |file| [file["path"], metrics(file)] }
        counts.reject { |_, cops| cops.empty? }
      rescue StandardError
        {}
      end

      def compare(now, before:)
        (now.keys | before.keys).sort.to_h do |path|
          [path, {"current" => now.fetch(path, {}).values.sum, "baseline" => before.fetch(path, {}).values.sum}]
        end
      end

      def regressed(now, before:, output:)
        files = now.select { |path, cops| cops.any? { |cop, n| n > before.dig(path, cop).to_i } }.keys
        files = output.scan(%r{[\w./-]+\.rb}).uniq.first(20) if files.empty?
        files.sort
      end

      def summary_banner(now, before:, passed:)
        raw = now.values.sum { |cops| cops.values.sum }
        base = before.values.sum { |cops| cops.values.sum }
        delta = raw - base
        tag = base.positive? ? (passed && raw < base ? "ratchet active; tighten baseline" : "ratchet active") : "target 0"
        "Sandi: #{raw} raw offenses vs baseline #{base} vs target 0 (#{delta.positive? ? "+#{delta}" : delta}; #{tag})\n"
      end
    end
  end
end
