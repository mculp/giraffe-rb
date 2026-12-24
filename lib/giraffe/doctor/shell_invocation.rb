# frozen_string_literal: true

module Giraffe
  class Doctor
    # The script a shell argv runs, following the shell's own rule: with -c set, it is the first operand.
    module ShellInvocation
      SHELLS = %w[sh bash zsh].freeze
      OPERAND_OPTION = /\A(?:[-+][a-zA-Z]*[oO]|--rcfile|--init-file)\z/
      COMMAND_FLAG = /\A-[a-zA-Z]*c/

      def self.script(argv)
        return unless SHELLS.include?(File.basename(argv.first.to_s))
        after_options(argv.drop(1), command: false)
      end

      def self.after_options(words, command:)
        word, *rest = words
        return (word if command) unless word.to_s.start_with?("-", "+")
        return (rest.first if command) if word == "--"
        rest = rest.drop(1) if word.match?(OPERAND_OPTION)
        after_options(rest, command: command || word.match?(COMMAND_FLAG))
      end
      private_class_method :after_options
    end
  end
end
