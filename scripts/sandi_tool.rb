#!/usr/bin/env ruby
# frozen_string_literal: true

# The registered "Sandi" workflow tool. It runs the same argv as the repository's required Sandi check, so the
# verdict is Sandi's own exit status, and reports it as the outputs pass, counts, regressed and excerpt on stdout.
# The tool itself exits 0 once it has reported; the gate blocks on `pass: false` and keeps the evidence.
# Counts are per-file RuboCop Metrics offenses against .sandi-baseline.json, so they explain a failure but never
# decide it. Usage: ruby scripts/sandi_tool.rb [baseline path]

require "json"
require "open3"

SANDI = %w[env RUBOCOP_CACHE_ROOT=.giraffe/cache RUBOCOP_OPTS=--cache\ false bundle exec sandi].freeze
RUBOCOP = %w[env RUBOCOP_CACHE_ROOT=.giraffe/cache bundle exec rubocop --cache false --format json].freeze
EXCERPT_BYTES = 2_000

def baseline(path)
  JSON.parse(File.read(path)).dig("offenses", "counts") || {}
rescue Errno::ENOENT, JSON::ParserError
  {}
end

def metrics(file)
  rows = file["offenses"].select { |row| row["cop_name"].start_with?("Metrics/") }
  rows.group_by { |row| row["cop_name"].delete_prefix("Metrics/") }.transform_values(&:size)
end

def current
  output, = Open3.capture2(*RUBOCOP, err: File::NULL)
  counts = JSON.parse(output).fetch("files").to_h { |file| [file["path"], metrics(file)] }
  counts.reject { |_, cops| cops.empty? }
rescue StandardError
  {}
end

def compare(now, before)
  (now.keys | before.keys).sort.to_h do |path|
    [path, {"current" => now.fetch(path, {}).values.sum, "baseline" => before.fetch(path, {}).values.sum}]
  end
end

def regressed(now, before, output)
  files = now.select { |path, cops| cops.any? { |cop, n| n > before.dig(path, cop).to_i } }.keys
  files = output.scan(%r{[\w./-]+\.rb}).uniq.first(20) if files.empty?
  files.sort
end

def summary_banner(now, before, passed)
  raw = now.values.sum { |cops| cops.values.sum }
  base = before.values.sum { |cops| cops.values.sum }
  delta = raw - base
  tag = base.positive? ? (passed && raw < base ? "ratchet active; tighten baseline" : "ratchet active") : "target 0"
  "Sandi: #{raw} raw offenses vs baseline #{base} vs target 0 (#{delta.positive? ? "+#{delta}" : delta}; #{tag})\n"
end

output, status = Open3.capture2e(*SANDI)
now, before = current, baseline(ARGV.fetch(0, ".sandi-baseline.json"))
excerpt = (summary_banner(now, before, status.success?) + output.to_s).byteslice(0, EXCERPT_BYTES).to_s.scrub
puts JSON.generate("pass" => status.success?, "counts" => compare(now, before),
                   "regressed" => status.success? ? [] : regressed(now, before, output),
                   "excerpt" => excerpt)
