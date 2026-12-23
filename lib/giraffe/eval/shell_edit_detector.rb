# frozen_string_literal: true

module Giraffe
  module Eval
    # Splits compound shell commands into chronological edit/command segments with chain boundaries and relative paths.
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
        entries = segments(command).map { |part| build_segment(part) }
        apply_result(entries, exit_code: exit_code, test_output: test_output) unless exit_code.nil?
        out.concat(entries)
        entries.select { |entry| entry[:kind] == :command }
      end

      def self.apply_result(entries, exit_code:, test_output: false)
        commands = entries.select { |entry| entry[:kind] == :command }
        return if commands.empty?
        assign_exits(entries, commands: commands, exit_code: exit_code)
        commands.last[:test_output] = true if test_output
      end

      def self.assign_exits(entries, commands:, exit_code:)
        last_chain = entries.last[:chain]
        return commands.select { |e| e[:chain] == last_chain && !e[:masked] }.each { |e| e[:exit_code] = 0 } if exit_code.zero?
        commands.last[:exit_code] = exit_code if commands.last[:chain] == last_chain && !commands.last[:masked]
      end

      def self.build_segment(part)
        found = paths(part[:text])
        return {kind: :edit, paths: found, chain: part[:chain], masked: part[:masked]} if found.any?
        {kind: :command, command: part[:text], exit_code: nil, test_output: false, chain: part[:chain], masked: part[:masked]}
      end

      def self.segments(command) = tokenize(command.to_s).reject { |item| item[:text].empty? }

      def self.tokenize(text)
        state = {buf: +"", quote: nil, chain: 0, await_and: false, skip: false, mask_next: false, out: []}
        text.chars.each_with_index { |ch, idx| step_char(ch, next_ch: text[idx + 1], state: state) }
        flush_segment(state, masked: state[:mask_next])
        state[:out]
      end

      def self.step_char(ch, next_ch:, state:)
        return state[:skip] = false if state[:skip]
        return if handle_quote(ch, state: state) || append_quoted(ch, state: state) || handle_delimiter(ch, next_ch: next_ch, state: state)
        state[:await_and] = false unless ch.match?(/[ \t]/)
        state[:buf] << ch
      end

      def self.append_quoted(ch, state:) = state[:quote] ? (state[:buf] << ch) : nil

      def self.handle_delimiter(ch, next_ch:, state:)
        return true if ch == "\n" && state[:await_and]
        return break_chain(state) || true if ch == ";" || ch == "\n"
        return flush_and(state) || true if ch == "&" && next_ch == "&"
        return flush_or(state) || true if ch == "|" && next_ch == "|"
        false
      end

      def self.handle_quote(ch, state:)
        return false unless ch == "'" || ch == '"'
        state[:quote] = state[:quote] == ch ? nil : (state[:quote].nil? ? ch : state[:quote])
        state[:buf] << ch
        true
      end

      def self.break_chain(state)
        flush_segment(state, masked: state[:mask_next])
        state.merge!(chain: state[:chain] + 1, await_and: false, mask_next: false)
      end

      def self.flush_and(state)
        flush_segment(state, masked: state[:mask_next])
        state.merge!(skip: true, await_and: true, mask_next: false)
      end

      def self.flush_or(state)
        flush_segment(state, masked: true)
        state.merge!(skip: true, await_and: false, mask_next: true)
      end

      def self.flush_segment(state, masked:)
        trimmed = state[:buf].strip
        state[:out] << {text: trimmed, chain: state[:chain], masked: masked} unless trimmed.empty?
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
                           :handle_quote, :break_chain, :flush_and, :flush_or, :flush_segment, :prefixes
    end
  end
end
