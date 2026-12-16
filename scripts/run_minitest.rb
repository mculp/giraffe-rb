#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "../lib/pr_graph/cli/run_minitest"

PrGraph::Cli::RunMinitest.call(ARGV) if $PROGRAM_NAME == __FILE__
