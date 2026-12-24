# frozen_string_literal: true

require "shellwords"

module Giraffe
  class Doctor
    # Names the browser, IPC or local-socket tool a command invokes. Only the program position counts, so a command
    # that merely mentions one (rg chrome docs) is not flagged.
    module BlockedTools
      WRAPPERS = %w[npx npm pnpm yarn bun bunx bundle exec dlx run env node command].freeze
      SHELLS = %w[sh bash zsh].freeze
      COMMAND_FLAG = /\A-[a-z]*c\z/
      # A run of text up to the next unquoted, unescaped ; | & or newline.
      SEGMENT = /(?:"(?:\\.|[^"\\])*"|'[^']*'|\\.|[^;|&\n"'\\])+/m
      TOOLS = /\A(?:playwright|puppeteer|cypress|skydive|(?:google[- ])?chrom(?:e|ium)(?:-browser|-headless)?)\z/i

      def self.find(argv)
        return from_script(script_of(argv)) if shell?(argv)
        program, subcommand = argv.drop_while { |word| wrapper?(word) }
        name = File.basename(program.to_s)
        return "orca plugin" if name == "orca" && subcommand == "plugin"
        name if name.match?(TOOLS)
      end

      def self.shell?(argv) = SHELLS.include?(File.basename(argv.first.to_s)) && !script_of(argv).nil?

      def self.script_of(argv)
        flag = argv.index { |word| word.match?(COMMAND_FLAG) }
        flag && argv[flag + 1]
      end

      def self.wrapper?(word) = WRAPPERS.include?(File.basename(word)) || word.start_with?("-") || word.include?("=")

      def self.from_script(script)
        script.scan(SEGMENT).filter_map { |segment| find(words(segment)) }.first
      end

      def self.words(segment)
        Shellwords.split(segment)
      rescue ArgumentError
        segment.split
      end
      private_class_method :shell?, :script_of, :wrapper?, :from_script, :words
    end
  end
end
