#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "../lib/pr_graph/cli/spec_audit"

PrGraph::Cli::SpecAudit.call(ARGV)
