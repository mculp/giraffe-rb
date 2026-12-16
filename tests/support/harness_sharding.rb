# frozen_string_literal: true

module HarnessSharding
  ENV_KEY = "GIRAFFE_TEST_SHARD"
  MINITEST_ORDER = Minitest::Test.method(:runnable_methods).unbind
  SPEC = /\A(\d+)\/(\d+)\z/

  Partition = Data.define(:index, :count) do
    def includes?(position) = position % count == index
  end

  def self.partition(spec)
    match = SPEC.match(spec)
    raise ArgumentError, "invalid GIRAFFE_TEST_SHARD=#{spec.inspect}; expected <index>/<count>" unless match
    index, count = match.captures.map(&:to_i)
    raise ArgumentError, "invalid GIRAFFE_TEST_SHARD=#{spec.inspect}; expected 0 <= index < count" unless count.positive? && index < count
    Partition.new(index: index, count: count)
  end

  def self.suites = Minitest::Runnable.runnables.select { |suite| suite.is_a?(self) }

  def self.runnable_methods = suites.flat_map(&:runnable_methods)

  def self.positions
    suites.flat_map { |suite| suite.methods_matching(/^test_/) }.sort.each_with_index.to_h
  end

  def runnable_methods
    ordered = MINITEST_ORDER.bind_call(self)
    partition = HarnessSharding.partition(ENV.fetch(ENV_KEY, "0/1"))
    return ordered if partition.count == 1
    positions = HarnessSharding.positions
    ordered.select { |name| partition.includes?(positions.fetch(name)) }
  end
end
