# frozen_string_literal: true

require_relative "inline_script"
require_relative "repo_paths"
require_relative "shell_segments"
require_relative "shell_stages"

module Giraffe
  module Eval
    # The repository files one shell command writes, by what it runs and not by the words it holds: a search for
    # "File.write" or a test run that is piped to tee edits nothing. A script saved elsewhere and run later is not read.
    class ShellWrites
      # An edit whose file cannot be told, such as a patch kept elsewhere, counts as a production edit.
      UNKNOWN = ["lib/unknown"].freeze
      EDITORS = {"sed" => /\A(?:-[nErsuz]*i|--in-place)/, "gsed" => /\A(?:-[nErsuz]*i|--in-place)/, "perl" => /\A-[pnlw0]*i/, "ruby" => /\A-[pnlw0]*i(?:\z|\.)/}.freeze
      SHELLS = %w[sh bash zsh].freeze
      DRY_PATCH = /\A--(?:check|stat|numstat|summary|dry-run)\z/

      # +whole+ is the command it is part of, where a loop names the files. +directory+ is where a cd left it, as RepoPaths
      # names it.
      def initialize(text, body: "", whole: text, directory: nil)
        @text, @body, @whole, @directory = text, body, whole, directory
      end

      def paths = ShellStages.of(text).flat_map { |stage| located(stage.outputs) + written_by(stage) }.uniq

      private

      attr_reader :text, :body, :whole, :directory

      def written_by(stage)
        return edited(stage) if in_place?(stage)
        return nested(stage) if SHELLS.include?(stage.program)
        return InlineScript.new(stage, body: body, directory: directory).writes if InlineScript.reads?(stage.program)
        utility(stage)
      end

      def utility(stage)
        return located(stage.operands) if %w[tee mv].include?(stage.program)
        return located(stage.operands.last(1)) if %w[cp install].include?(stage.program)
        return git(stage) if stage.program == "git"
        return patched(stage) if stage.program == "patch"
        stage.program == "find" ? executed(stage) : []
      end

      def located(words) = words.filter_map { |word| RepoPaths.from(directory, word: word) }

      def in_place?(stage)
        flag = EDITORS[stage.program]
        flag && stage.arguments.any? { |word| flag.match?(word) }
      end

      # The files may come from a loop, a glob or xargs; only files that are plainly elsewhere are not the repository's.
      def edited(stage)
        found = located(stage.operands)
        return found if found.any? || directory == "" || stage.operands.last.to_s.match?(%r{\A(?:/|~)})
        known(RepoPaths.scan(whole))
      end

      def patched(stage)
        stage.arguments.any? { |word| DRY_PATCH.match?(word) } ? [] : known(RepoPaths.scan(body.scan(%r{^(?:\+\+\+|---|rename (?:from|to)) (?:[ab]/)?(\S+)}).join("\n")))
      end

      def git(stage)
        return patched(stage) if stage.operands.first == "apply"
        stage.operands.first == "mv" ? located(stage.operands.drop(1)) : []
      end

      def executed(stage)
        words = stage.arguments.drop_while { |word| !word.start_with?("-exec") }.drop(1)
        words.empty? ? [] : written_by(ShellStages::Stage.new(words, []))
      end

      def nested(stage)
        flag = stage.arguments.index { |word| word.match?(/\A-[a-z]*c\z/) }
        script = flag ? stage.arguments[flag + 1] : (body if stage.operands.empty?)
        ShellSegments.of(script, directory: directory).flat_map { |segment| self.class.new(segment.text, body: segment.body, whole: script, directory: segment.directory).paths }
      end

      def known(paths) = paths.empty? ? UNKNOWN : paths
    end
  end
end
