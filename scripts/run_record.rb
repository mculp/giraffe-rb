#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "../lib/pr_graph/records/run_record"

PrGraph::RunRecord::Command.new.call(ARGV) if $PROGRAM_NAME == __FILE__
