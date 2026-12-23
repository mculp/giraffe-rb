# frozen_string_literal: true

require_relative "repo_paths"
require_relative "script_target"

module Giraffe
  module Eval
    # A Python, Ruby or Node program given on the command line or in a heredoc, and the repository files it writes.
    # A program that only reads or prints writes none.
    class InlineScript
      ARGUMENT = /(?:[^(),]|\((?:[^()]|\([^()]*\))*\))+/
      RECEIVER = /[\w.\[\]]*(?:\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\))?/
      WRITE_MODE = /['"][rbt]*[wax+][^'"]*['"]/
      OPEN = [/\bopen\w*\(\s*(#{ARGUMENT}),(?:[^()]*?\bmode\s*[=:]\s*)?\s*#{WRITE_MODE}/,
              /(#{RECEIVER})\.open\(\s*(?:mode\s*=\s*)?#{WRITE_MODE}/].freeze
      PYTHON = [*OPEN, /(#{RECEIVER})\.write_(?:text|bytes)\s*\(/,
                /\b(?:shutil\.(?:copy\w*|move)|os\.(?:rename|replace))\(\s*#{ARGUMENT},\s*(#{ARGUMENT})/,
                /\bfileinput\.\w+\(\s*(#{ARGUMENT}),[^()]*inplace\s*=\s*(?:True|1)/].freeze
      RUBY = [*OPEN, /\b(?:File|IO)\.(?:bin)?write[\s(]\s*(#{ARGUMENT})/, /\b(Pathname(?:\.new)?#{RECEIVER})\.(?:bin)?write\b/,
              /\bFileUtils\.(?:cp|mv|copy|move|install)\w*[\s(]\s*#{ARGUMENT},\s*(#{ARGUMENT})/].freeze
      NODE = [*OPEN, /\b(?:write|append)File(?:Sync)?\(\s*(#{ARGUMENT})/,
              /\b(?:copyFile|rename)(?:Sync)?\(\s*#{ARGUMENT},\s*(#{ARGUMENT})/].freeze
      LANGUAGES = {/\Apython[\d.]*\z/ => [PYTHON, /\A-[A-Za-z]*c\z/], /\Aruby[\d.]*\z/ => [RUBY, /\A-(?!I|r)\w*e\z/],
                   /\Anode\z/ => [NODE, /\A(?:-e|-p|-pe|--eval|--print)\z/]}.freeze
      # Text a program writes is not code it runs: a test it adds may itself write files.
      QUOTED_TEXT = [/"""(?:\\.|[^\\])*?"""/m, /'''(?:\\.|[^\\])*?'''/m].freeze
      RUBY_HEREDOC = /(<<[~-]?(['"]?)([A-Z]\w*)\2[^\n]*\n).*?^[ \t]*\3$/m

      def self.reads?(program) = LANGUAGES.keys.any? { |name| name.match?(program) }

      def initialize(stage, body:, directory: nil)
        @stage, @body, @directory = stage, body, directory
        @calls, @flag = LANGUAGES.find { |name, _| name.match?(stage.program) }.last
      end

      def writes
        targets = calls.flat_map { |call| code.scan(call).flatten }
        targets.flat_map { |target| ScriptTarget.new(target, code: code, arguments: stage.arguments, directory: directory).paths }.uniq
      end

      private

      attr_reader :stage, :body, :directory, :calls, :flag

      def code = @code ||= [*QUOTED_TEXT.map { |text| [text, '""'] }, [RUBY_HEREDOC, '\1']].reduce(given) { |text, (quoted, kept)| text.gsub(quoted, kept) }

      def given
        words = stage.arguments
        inline = words.each_cons(2).filter_map { |option, value| value if flag.match?(option) }
        return inline.join("\n") if inline.any?
        words.first.nil? || words.first.start_with?("-") ? body : ""
      end
    end
  end
end
