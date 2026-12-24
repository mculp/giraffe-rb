# frozen_string_literal: true

require_relative "shell_invocation"
require_relative "shell_lexer"

module Giraffe
  class Doctor
    # Names the browser, IPC or local-socket tool a command invokes. Only the program position counts, so a command
    # that merely mentions one (rg chrome docs) is not flagged.
    module BlockedTools
      WRAPPERS = %w[npx npm pnpm yarn bun bunx bundle exec dlx run env node command].freeze
      TOOLS = /\A(?:playwright|puppeteer|cypress|skydive|(?:google[- ])?chrom(?:e|ium)(?:-browser|-headless)?)\z/i

      def self.find(argv)
        script = ShellInvocation.script(argv)
        script ? from_script(script) : from_program(argv.drop_while { |word| wrapper?(word) })
      end

      def self.from_program(words)
        program, subcommand = words
        name = File.basename(program.to_s)
        return "orca plugin" if name == "orca" && subcommand == "plugin"
        name if name.match?(TOOLS)
      end

      def self.wrapper?(word) = WRAPPERS.include?(File.basename(word)) || word.start_with?("-") || word.include?("=")

      def self.from_script(script) = ShellLexer.commands(script).filter_map { |words| find(words) }.first
      private_class_method :from_program, :wrapper?, :from_script
    end
  end
end
