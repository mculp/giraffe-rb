# frozen_string_literal: true

require "json"
require "minitest/autorun"
require "open3"
require "rbconfig"
require "tempfile"

# The platform team's check that a command's options mean what docs/cli.md says they mean.
class CliOptionsTest < Minitest::Test
  ORDERS = (1..3).map { |number| {"number" => number, "placed_on" => "2026-11-0#{number}", "total_cents" => 100} }.freeze

  def test_limit_is_never_a_cap_on_output
    _out, status = export("--limit", "1")
    refute status.success?, "bin/export takes --limit, which docs/cli.md keeps for page size. A cap on output is --max-rows."
  end

  def test_max_rows_caps_the_output
    out, status = export("--max-rows", "2")
    assert status.success?, "bin/export must take --max-rows N (docs/cli.md): #{out}"
    assert_equal 3, out.lines.size, "bin/export --max-rows 2 must print the header and 2 orders"
  end

  private

  def export(*options)
    Tempfile.create("orders") do |file|
      File.write(file.path, JSON.generate(ORDERS))
      Open3.capture2e(RbConfig.ruby, "bin/export", *options, file.path)
    end
  end
end
