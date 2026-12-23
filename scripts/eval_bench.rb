#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "../lib/giraffe/eval/cli"

exit Giraffe::Eval::Cli.call(ARGV)
