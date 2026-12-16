#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "../lib/pr_graph/program/program"
require_relative "../lib/pr_graph/program/cli"

PrGraph::Programs::Cli.run(ARGV) if $PROGRAM_NAME == __FILE__
