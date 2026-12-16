#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "../lib/pr_graph/cli/outcomes"

PrGraph::Cli::Outcomes.call(ARGV)
