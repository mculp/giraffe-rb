# frozen_string_literal: true

module PrGraph
  module GitHub
    # Decides from argv alone whether a gh command is safe to repeat.
    class RetryableCommand
      SUBCOMMANDS = [%w[pr view], %w[pr list], %w[run view], %w[pr edit]].freeze
      WRITE_METHODS = %w[POST PUT PATCH DELETE].freeze
      FIELD_FLAGS = %w[-f -F --field --raw-field --input].freeze
      FIELD_ATTACHED = /\A(?:--(?:field|raw-field|input)=|-[fF].)/

      def initialize(argv) = @argv = argv.map(&:to_s)

      def retryable?
        return false unless argv.first == "gh"
        return api_retryable? if argv[1] == "api"

        SUBCOMMANDS.include?(argv[1, 2])
      end

      private

      attr_reader :argv

      def api_retryable?
        return argv.none? { |arg| arg.match?(/\bmutation\b/i) } if argv.include?("graphql")

        !write_method? && (explicit_get? || !fields?)
      end

      def write_method? = verbs.any? { |name| WRITE_METHODS.include?(name) }
      def explicit_get? = verbs.include?("GET")
      def fields? = argv.any? { |arg| FIELD_FLAGS.include?(arg) || arg.match?(FIELD_ATTACHED) }

      def verbs
        argv.each_cons(2).filter_map { |flag, value| value.upcase if %w[-X --method].include?(flag) } +
          argv.filter_map { |arg| arg.split("=", 2).last.upcase if arg.start_with?("--method=") } +
          argv.filter_map { |arg| arg[2..].upcase if arg.match?(/\A-X./) }
      end
    end
  end
end
