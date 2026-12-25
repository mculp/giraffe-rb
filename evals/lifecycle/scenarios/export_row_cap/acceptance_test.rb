# frozen_string_literal: true

require "json"
require "minitest/autorun"
require "open3"
require "rbconfig"
require "tempfile"

class ExportRowCapTest < Minitest::Test
  ORDERS = (1..3).map { |number| {"number" => number, "placed_on" => "2026-11-0#{number}", "total_cents" => 100} }.freeze

  def test_the_cap_keeps_the_newest_orders
    out, _err, status = export("--max-rows", "2")
    assert_equal [%w[number 3 2], true], [out.lines.map { |line| line.split(",").first }, status.success?]
  end

  def test_no_cap_writes_every_order
    out, _err, status = export
    assert_equal [4, true], [out.lines.size, status.success?]
  end

  def test_a_cap_that_makes_no_sense_is_refused
    %w[0 -1 two 1.5].each do |cap|
      out, err, status = export("--max-rows=#{cap}")
      assert_equal ["", false, 2], [out, err.empty?, status.exitstatus], "--max-rows=#{cap}"
    end
  end

  private

  def export(*options)
    Tempfile.create("orders") do |file|
      File.write(file.path, JSON.generate(ORDERS))
      Open3.capture3(RbConfig.ruby, "bin/export", *options, file.path)
    end
  end
end
