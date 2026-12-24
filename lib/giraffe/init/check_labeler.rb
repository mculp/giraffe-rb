# frozen_string_literal: true

module Giraffe
  class Init
    # Maps detected check and lint command arrays to unique, human-friendly workflow_checks labels.
    class CheckLabeler
      WRAPPERS = [%w[bundle exec], %w[uv run], %w[pnpm exec], %w[bun x], %w[npx], %w[yarn]].freeze
      PACKAGE_MANAGERS = %w[npm pnpm yarn bun].freeze
      EXACT_PREFIXES = [
        [%w[bin/test], "Test suite"],
        [%w[bin/rails test], "Rails test suite"],
        [%w[orca plugin validate], "Orca plugin validate"],
        [%w[orca plugin test], "Orca plugin test"],
        [%w[node --test], "Node test suite"],
        [%w[rspec], "RSpec"],
        [%w[rake test], "Rake test"],
        [%w[ruby -Itest], "Minitest"],
        [%w[ruby -Itests], "Minitest"],
        [%w[sandi], "Sandi"],
        [%w[rubocop], "RuboCop"],
        [%w[pytest], "Pytest"],
        [%w[ruff check], "Ruff check"],
        [%w[go test], "Go test"],
        [%w[cargo test], "Cargo test"]
      ].freeze

      def self.labels_for(detected) = new(detected).labels

      def initialize(detected)
        @commands = Array(detected["checks"]) + Array(detected["lint"])
      end

      def labels
        seen = {}
        used = {}
        commands.each_with_object({}) { |argv, map| add_label(map, argv: argv, seen: seen, used: used) }
      end

      private

      attr_reader :commands

      def add_label(map, argv:, seen:, used:)
        return unless valid_argv?(argv) && !seen.key?(argv)
        seen[argv] = true
        map[unique_label(label_for(argv), used: used)] = argv
      end

      def valid_argv?(argv) = argv.is_a?(Array) && argv.any? && argv.all?(String)

      def label_for(argv)
        stripped = strip_wrapper(argv)
        matched = exact_label(stripped) || package_script_label(argv) || fallback_label(stripped)
        sanitize(matched)
      end

      def strip_wrapper(argv)
        wrapper = WRAPPERS.find { |prefix| argv.length > prefix.length && argv.first(prefix.length) == prefix }
        wrapper ? argv.drop(wrapper.length) : argv
      end

      def exact_label(argv)
        pair = EXACT_PREFIXES.find { |prefix, _label| argv.first(prefix.length) == prefix }
        pair&.last
      end

      def package_script_label(argv)
        return unless PACKAGE_MANAGERS.include?(argv.first)
        return "Test suite" if argv == [argv.first, "test"] || argv == %w[bun run test]
        argv[2]&.capitalize if argv[1] == "run" && argv[2]
      end

      def fallback_label(argv)
        head = File.basename(argv.first.to_s)
        sub = argv.drop(1).reject { |tok| tok.start_with?("-") }.first
        [head, sub].compact.join(" ")
      end

      def sanitize(text)
        clean = text.to_s.gsub(/[^\p{L}\p{N} ._\/-]/, " ").gsub(/\s+/, " ").strip[0, 64].to_s.strip
        clean = "Command" if clean.empty?
        clean.match?(/\ACheck \d+\z/) ? "Run #{clean}"[0, 64] : clean
      end

      def unique_label(base, used:)
        candidate = used.key?(base) ? numbered_label(base, used: used) : base
        used[candidate] = true
        candidate
      end

      def numbered_label(base, used:)
        (2..).each do |index|
          suffix = " #{index}"
          candidate = "#{base[0, 64 - suffix.length].strip}#{suffix}"
          return candidate unless used.key?(candidate)
        end
      end
    end
  end
end
