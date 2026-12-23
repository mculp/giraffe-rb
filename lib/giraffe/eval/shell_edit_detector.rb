# frozen_string_literal: true

require_relative "repo_paths"
require_relative "shell_segments"
require_relative "shell_writes"

module Giraffe
  module Eval
    # Turns a shell command into chronological edit and command entries, each on the chain whose exit status it shares.
    module ShellEditDetector
      PIPEFAIL = /\bset\s+-\S*o\s+pipefail\b/
      TEST_OUTPUT = /\b\d+\s+runs?,\s+\d+\s+assertions?\b/i

      def self.paths(command)
        ShellSegments.of(command).flat_map { |segment| written(segment, whole: command) }.uniq
      end

      def self.append_command(command, out:, exit_code: nil, test_output: false)
        entries = ShellSegments.of(command).map { |segment| entry(segment, whole: command) }
        apply_result(entries, exit_code: exit_code, test_output: test_output) unless exit_code.nil?
        out.concat(entries)
        entries.select { |entry| entry[:kind] == :command }
      end

      # A pipe reports only its last program, so a piped command passed only if the tests' own summary is there to say so.
      def self.apply_result(entries, exit_code:, test_output: false)
        commands = entries.select { |entry| entry[:kind] == :command }
        return if commands.empty?
        commands.each { |entry| entry[:piped] = false } if test_output
        assign_exits(entries, commands: commands, exit_code: exit_code)
        commands.last[:test_output] = true if test_output
      end

      def self.assign_exits(entries, commands:, exit_code:)
        known = commands.select { |entry| entry[:chain] == entries.last[:chain] && !entry[:masked] }
        return known.each { |entry| entry[:exit_code] = 0 unless entry[:piped] } if exit_code.zero?
        commands.last[:exit_code] = exit_code if known.include?(commands.last)
      end

      def self.entry(segment, whole:)
        found, shared = written(segment, whole: whole), {chain: segment.chain, masked: segment.masked, piped: segment.piped? && !PIPEFAIL.match?(whole.to_s)}
        return {kind: :edit, paths: found, **shared} if found.any?
        {kind: :command, command: segment.text.gsub("$PWD/", ""), exit_code: nil, test_output: false, **shared}
      end

      def self.written(segment, whole:) = ShellWrites.new(segment.text, body: segment.body, whole: whole.to_s, directory: segment.directory).paths

      def self.relative(path, repo_dir:) = RepoPaths.relative(path, repo_dir: repo_dir)
      def self.localize(command, repo_dir:) = RepoPaths.localize(command, repo_dir: repo_dir)
      private_class_method :assign_exits, :entry, :written
    end
  end
end
