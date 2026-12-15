#!/usr/bin/env ruby
# frozen_string_literal: true

# Runs one Minitest file, narrowed to the test method enclosing a line when the argument names one.
#
# Usage: run_minitest.rb path[:line]
# A missing, non-numeric or out-of-test line runs the whole file, so a run never silently executes zero tests.
module RunMinitest
  TEST_DEF = /\A([ \t]*)def[ \t]+(test_[A-Za-z0-9_]+)(?:\([ \t]*\))?[ \t]*(?:#.*)?\r?\n?\z/
  ANY_DEF = /\A\s*def\s/

  # The Minitest name of the test whose body holds the 1-based line, or nil.
  def self.test_name(lines, line)
    return nil unless line&.between?(1, lines.size)

    start = (line - 1).downto(0).find { |index| lines[index].match?(ANY_DEF) }
    start && enclosing_test(lines, start, line)
  end

  def self.enclosing_test(lines, start, line)
    match = TEST_DEF.match(lines[start])
    return nil unless match

    closing = /\A#{match[1]}end\b/
    return nil if lines[(start + 1)...line].any? { |text| text.match?(closing) }

    match[2]
  end

  def self.command(argument)
    path, line = argument.split(":", 2)
    number = Integer(line, 10, exception: false) if line
    name = test_name(File.readlines(path), number)
    name ? ["ruby", path, "-n", name] : ["ruby", path]
  end
end

exec(*RunMinitest.command(ARGV.fetch(0))) if $PROGRAM_NAME == __FILE__
