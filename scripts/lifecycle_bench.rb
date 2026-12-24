#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "../lib/giraffe/eval/lifecycle/cli"

exit Giraffe::Eval::Lifecycle::Cli.call(ARGV)
