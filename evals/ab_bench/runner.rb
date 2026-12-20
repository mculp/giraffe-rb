#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "cli"

exit(GiraffeAbBench::Cli.run(ARGV)) if __FILE__ == $PROGRAM_NAME
