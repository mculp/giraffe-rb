# frozen_string_literal: true

require "rbconfig"
require "shellwords"

module Giraffe
  module Steps
    class Reproduce
      # The language a probe is written in: the file that holds it, the program that runs it, and the arguments
      # that have it check the syntax without running it.
      ProbeStack = Data.define(:language, :file, :program, :syntax_check, :local_program) do
        def label = "#{program_name} stored-#{file}"
        def program_name = file.end_with?(".rb") ? "ruby" : program

        # A repository's own interpreter, from the first directory that has one, is the one that can load its dependencies.
        def program_in(*dirs)
          return program unless local_program
          dirs.flat_map { |dir| Dir.glob(local_program, base: dir).map { |path| File.join(dir, path) } }.first || program
        end

        # What the model is told, so that the source it writes is the source the harness can run.
        def to_input = {"language" => language, "file" => file, "run_with" => program_name}
      end

      class ProbeStack
        PYTHON_SYNTAX = "import sys; compile(open(sys.argv[1], encoding='utf-8').read(), sys.argv[1], 'exec')"
        RUBY = new(language: "Ruby", file: "probe.rb", program: RbConfig.ruby, syntax_check: ["-c"], local_program: nil)
        NODE = new(language: "JavaScript (ES module)", file: "probe.mjs", program: "node", syntax_check: ["--check"], local_program: nil)
        PYTHON = new(language: "Python 3", file: "probe.py", program: "python3", syntax_check: ["-c", PYTHON_SYNTAX],
                     local_program: "{.venv,venv}/bin/python3")

        # In order of precedence when a directory holds more than one and nothing configured settles it.
        MANIFESTS = {
          RUBY => "{Gemfile,*.gemspec}", NODE => "{package.json,orca-plugin.json}",
          PYTHON => "{pyproject.toml,setup.py,setup.cfg,requirements.txt,Pipfile}"
        }.freeze
        WORDS = {
          RUBY => %w[ruby bundle bundler rspec rake rails minitest .rb],
          NODE => %w[node nodejs npm npx pnpm pnpx yarn bun bunx tsx ts-node jest vitest mocha .js .mjs .cjs .ts .mts],
          PYTHON => %w[python pytest py.test uv uvx poetry pipenv pdm hatch tox nox .py]
        }.flat_map { |stack, words| words.map { |word| [word, stack] } }.to_h.freeze

        # The spec_command says how this repository runs a test, so it decides. Without one, a single kind of manifest
        # does, then checks that all agree.
        def self.resolve(dir, config: {})
          found = MANIFESTS.select { |_stack, glob| Dir.glob(glob, base: dir).any? }.keys
          of_command(config["spec_command"]) || (found.first if found.one?) || of_checks(config["checks"]) || found.first || RUBY
        end

        def self.of_checks(commands)
          stacks = Array(commands).filter_map { |argv| of_command(argv) }.uniq
          stacks.first if stacks.one?
        end

        # The first word that names a language's tool or script. Options and VAR=value settings name neither.
        def self.of_command(argv)
          words = Array(argv).flat_map { |arg| shell_words(arg) }.grep_v(/\A-|=/)
          words.lazy.filter_map { |word| WORDS[tool_name(word)] || WORDS[File.extname(word)] }.first
        end

        def self.tool_name(word) = File.basename(word).sub(/(?<=[a-z])@?\d[\d.]*\z/, "")

        def self.shell_words(arg)
          Shellwords.split(arg)
        rescue ArgumentError
          arg.split
        end

        private_class_method :of_checks, :of_command, :tool_name, :shell_words
      end
    end
  end
end
