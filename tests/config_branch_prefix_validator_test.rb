# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../lib/giraffe/config"

class ConfigBranchPrefixValidatorTest < Minitest::Test
  def test_rejects_bad_text_prefixes_naming_the_key
    ["", "  ", "-bad", "/abs", "a/../b", "bad..ref", "has space", "foo.lock", "a//b", "a\tb", "x~", "a:b"].each do |value|
      error = assert_raises(Giraffe::Error, value.inspect) { build(value) }
      assert_match(/\Abranch_prefix must /, error.message, value.inspect)
    end
  end

  def test_rejects_non_strings_as_must_be_text
    [nil, 5, ["giraffe/"]].each do |value|
      error = assert_raises(Giraffe::Error) { build(value) }
      assert_equal "branch_prefix must be text", error.message
    end
  end

  def test_accepts_valid_prefixes_without_mutating_data
    %w[giraffe/ feat team/giraffe].each do |value|
      assert_equal "#{value.chomp('/')}/", build(value)["branch_prefix"]
    end
  end

  private

  def build(value)
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge("repo" => Dir.pwd, "spec_command" => ["ruby", "{spec}"], "checks" => [["true"]], "branch_prefix" => value), resolved: false)
  end
end
