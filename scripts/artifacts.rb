#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "../lib/pr_graph/cli/artifacts"

PrGraph::Cli::Artifacts.call(ARGV)
