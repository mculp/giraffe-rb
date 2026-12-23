# frozen_string_literal: true

module Giraffe
  module Eval
    # Splits compound shell commands into chronological edit/command segments and normalizes repo-relative paths.
    module ShellEditDetector
      PATTERN = /\b(?:sed\s+-i|perl\s+-p?i|git\s+apply|patch\s+-|tee\s+|File\.write|File\.binwrite|IO\.write)\b|>{1,2}\s*(?:\.\/)?(?:lib|scripts|bin|tests)\//
      FILE_REF = %r{(?:\./)?(?:lib|scripts|bin|tests)/[A-Za-z0-9_./-]+\.[a-z]+}
      TEST_OUTPUT = /\b\d+\s+runs?,\s+\d+\s+assertions?\b/i

      def self.paths(command)
        return [] unless PATTERN.match?(command.to_s)
        found = command.to_s.scan(FILE_REF).map { |path| path.delete_prefix("./") }.uniq
        found.empty? ? ["lib/unknown"] : found
      end

      def self.append_command(command, out:, exit_code: nil, test_output: false)
        parts = segments(command)
        entries = parts.map { |part| build_segment(part[:text], chained: part[:chained]) }
        apply_result(entries, exit_code: exit_code, test_output: test_output) unless exit_code.nil?
        out.concat(entries)
        entries.select { |entry| entry[:kind] == :command }
      end

      def self.apply_result(entries, exit_code:, test_output: false)
        commands = entries.select { |entry| entry[:kind] == :command }
        return if commands.empty?
        assign_exits(commands, exit_code: exit_code)
        commands.last[:test_output] = true if test_output
      end

      def self.assign_exits(commands, exit_code:)
        return commands.each { |entry| entry[:exit_code] = 0 } if exit_code.zero? && commands.all? { |entry| entry[:chained] }
        commands.last[:exit_code] = exit_code
      end

      def self.build_segment(text, chained:)
        found = paths(text)
        return {kind: :edit, paths: found, chained: chained} if found.any?
        {kind: :command, command: text, exit_code: nil, test_output: false, chained: chained}
      end

      def self.segments(command)
        tokens = tokenize(command.to_s)
        tokens.reject { |item| item[:text].empty? }
      end

      def self.tokenize(text)
        state = {buf: +"", quote: nil, chained: false, out: []}
        text.chars.each_with_index { |ch, idx| step_char(ch, next_ch: text[idx + 1], state: state) }
        flush_segment(state, chained: state[:chained])
        state[:out]
      end

      def self.step_char(ch, next_ch:, state:)
        return if handle_quote(ch, state: state) || append_quoted(ch, state: state) || handle_delimiter(ch, next_ch: next_ch, state: state)
        state[:prev_and] = false
        state[:buf] << ch
      end

      def self.append_quoted(ch, state:)
        state[:buf] << ch if state[:quote]
      end

      def self.handle_delimiter(ch, next_ch:, state:)
        return flush_delimiter(state, chained: false) || true if ch == ";" || ch == "\n"
        return flush_and(state) || true if ch == "&" && next_ch == "&"
        ch == "&" && state[:prev_and]
      end

      def self.handle_quote(ch, state:)
        return false unless ch == "'" || ch == '"'
        state[:quote] = state[:quote] == ch ? nil : (state[:quote].nil? ? ch : state[:quote])
        state[:buf] << ch
        true
      end

      def self.flush_and(state)
        state[:prev_and] = true
        flush_delimiter(state, chained: true)
      end

      def self.flush_delimiter(state, chained:)
        flush_segment(state, chained: chained || state[:chained])
        state[:chained] = chained
      end

      def self.flush_segment(state, chained:)
        trimmed = state[:buf].strip
        state[:out] << {text: trimmed, chained: chained} unless trimmed.empty?
        state[:buf] = +""
      end

      def self.relative(path, repo_dir:)
        text = path.to_s
        return text unless repo_dir
        matched = prefixes(repo_dir).find { |prefix| text.start_with?("#{prefix}/") }
        matched ? text.delete_prefix("#{matched}/") : text
      end

      def self.prefixes(repo_dir)
        [repo_dir, File.realpath(repo_dir)].uniq
      rescue SystemCallError
        [repo_dir]
      end
      private_class_method :assign_exits, :build_segment, :tokenize, :step_char, :append_quoted, :handle_delimiter,
                           :handle_quote, :flush_and, :flush_delimiter, :flush_segment, :prefixes
    end
  end
end
