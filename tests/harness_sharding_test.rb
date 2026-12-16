# frozen_string_literal: true

require_relative "support/harness_fixture"

class HarnessShardingTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_harness_test_sharding_partitions_methods_preserves_order_and_rejects_invalid_specs
    ENV.delete("GIRAFFE_TEST_SHARD")
    all = HarnessSharding.runnable_methods
    refute_equal all.sort, all, "unsharded harness suites must keep Minitest's seeded random order"
    [1, 2, 3, 4, 5, 7, 8].each { |count| assert_partition(all, count: count) }
    assert_invalid_shards
  end

  private

  def assert_partition(all, count:)
    shards = (0...count).map { |index| runnable_shard(index, count: count) }
    assert_equal all.size, shards.sum(&:size), "shard count #{count} must cover every test exactly once"
    assert_equal all.sort, shards.flatten.sort, "shard count #{count} must form a disjoint partition"
    shards.each { |shard| assert_equal all.select { |name| shard.include?(name) }, shard, "each shard must preserve Minitest's random order" }
    assert_equal count, shards.uniq.size if count <= all.size
  end

  def runnable_shard(index, count:)
    ENV["GIRAFFE_TEST_SHARD"] = "#{index}/#{count}"
    HarnessSharding.runnable_methods
  end

  def assert_invalid_shards
    %w[4/4 5/4 -1/4 0/0 0/-1 1 0/4/1 a/4 0/b].push("").each do |bad|
      ENV["GIRAFFE_TEST_SHARD"] = bad
      assert_raises(ArgumentError, "expected #{bad.inspect} to be rejected") { HarnessSharding.runnable_methods }
    end
  end
end
