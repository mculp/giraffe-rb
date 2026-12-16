#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "../lib/pr_graph/cli/pr_ci"

PrGraph::Cli::PrCi.call(ARGV)
