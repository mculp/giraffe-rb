#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "../lib/pr_graph/cli/events"

PrGraph::Cli::Events.call(ARGV)
