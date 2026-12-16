#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "../lib/pr_graph/contracts/temper_grounding"
require_relative "../lib/pr_graph/contracts/temper_grounding_cli"

PrGraph::Contracts::TemperGroundingCli.new.run(ARGV) if $PROGRAM_NAME == __FILE__
