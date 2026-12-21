#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "../lib/giraffe/auspecs/cli"

Giraffe::Auspecs::Cli.new(ARGV).call
