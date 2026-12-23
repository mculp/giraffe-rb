# frozen_string_literal: true

require "minitest/autorun"
require "timeout"
require "tmpdir"
require_relative "../lib/giraffe/once"
require_relative "../lib/giraffe/ordered_pool"

class OrderedPoolTest < Minitest::Test
  Boom = Class.new(StandardError)

  def test_results_keep_the_order_of_the_items_whichever_finishes_first
    gates = Array.new(3) { Queue.new }
    results = map([0, 1, 2], limit: 3) { |item| finish_in_reverse(item, gates: gates) }
    assert_equal %w[item-0 item-1 item-2], results
  end

  private def finish_in_reverse(item, gates:)
    gates[item].pop if item < 2
    gates[item - 1] << :go if item.positive?
    "item-#{item}"
  end

  def test_no_more_than_the_limit_run_at_once
    busy = Queue.new
    counts = map((1..12).to_a, limit: 3) { |item| count_while_busy(item, busy: busy) }
    assert_equal 3, counts.max
  end

  private def count_while_busy(item, busy:)
    busy << item
    sleep 0.02
    busy.size.tap { busy.pop }
  end

  def test_one_item_or_a_limit_of_one_starts_no_thread
    assert_equal [Thread.current], map([:only], limit: 4) { Thread.current }
    assert_equal [Thread.current] * 3, map([1, 2, 3], limit: 1) { Thread.current }
    assert_empty map([], limit: 4) { flunk "there is nothing to do" }
  end

  def test_the_error_is_the_earliest_items_even_when_a_later_one_fails_first
    later_failed = Queue.new
    error = assert_raises(Boom) do
      map([0, 1], limit: 2) { |item| item.zero? ? later_failed.pop : later_failed << :failed; raise Boom, "item-#{item}" }
    end
    assert_equal "item-0", error.message
  end

  def test_nothing_starts_after_a_failure
    started = Queue.new
    assert_raises(Boom) { map((0..20).to_a, limit: 2) { |item| fail_first(item, started: started) } }
    assert_equal [0, 1], Array.new(started.size) { started.pop }.sort
  end

  # The first item fails once the second has started, which is then held until the pool has heard of the failure.
  private def fail_first(item, started:)
    started << item
    sleep 0.005 until started.size > 1
    raise Boom if item.zero?
    sleep 0.005 until Giraffe::Command.stopped?
  end

  def test_an_exception_that_is_not_a_standard_error_reaches_the_caller
    assert_raises(NotImplementedError) { map([1, 2], limit: 2) { raise NotImplementedError } }
  end

  private

  def map(items, limit:, &) = Timeout.timeout(20) { Giraffe::OrderedPool.map(items, limit: limit, &) }
end

class OrderedPoolCommandTest < Minitest::Test
  def test_a_failure_stops_the_commands_of_later_items_only
    Dir.mktmpdir do |directory|
      error = assert_raises(Giraffe::Error) { Giraffe::OrderedPool.map([0, 1, 2], limit: 3) { |item| step(item, directory: directory) } }
      assert_equal "item-1", error.message
      assert_equal %w[finished-0 started-2], Dir.children(directory).sort, "the earlier item finished, and the later one was cut short"
    end
  end

  private def step(item, directory:)
    return wait_then_fail(directory) if item == 1
    body = item.zero? ? "sleep 0.3; touch finished-0" : "touch started-2; sleep 30; touch finished-2"
    Giraffe::Command.new.capture(["/bin/sh", "-c", body], cwd: directory)
  end

  private def wait_then_fail(directory)
    sleep 0.005 until File.exist?(File.join(directory, "started-2"))
    raise Giraffe::Error, "item-1"
  end

  def test_an_interrupted_caller_leaves_no_command_running
    Dir.mktmpdir do |directory|
      assert_raises(Timeout::Error) { Timeout.timeout(1) { Giraffe::OrderedPool.map([0, 1], limit: 2) { |item| linger(item, directory: directory) } } }
      assert_both_gone(Dir.glob(File.join(directory, "*.pid")).map { |path| File.read(path).to_i })
    end
  end

  private def assert_both_gone(pids)
    assert_equal 2, pids.length
    pids.each { |pid| assert_raises(Errno::ESRCH) { Process.kill(0, pid) } }
  end

  private def linger(item, directory:)
    Giraffe::Command.new.capture(["/bin/sh", "-c", "echo $$ > #{item}.pid; exec sleep 30"], cwd: directory)
  end

  def test_cleanup_runs_its_commands_after_the_thread_was_stopped
    thread = Thread.new { Thread.stop || [cancelled?, Giraffe::Command.cleanup { cancelled? }, cancelled?] }
    Giraffe::Command.stop(thread)
    sleep 0.005 until thread.stop?
    assert_equal [true, false, true], thread.run.value
  end

  private def cancelled?
    Giraffe::Command.new.capture(["/usr/bin/true"], cwd: Dir.pwd) && false
  rescue Giraffe::Cancelled
    true
  end
end

class OnceTest < Minitest::Test
  Kept = Class.new(StandardError)
  Passing = Class.new(StandardError)

  def test_every_thread_gets_the_value_worked_out_once
    calls = Queue.new
    once = Giraffe::Once.new { calls << 1; sleep 0.05; :value }
    assert_equal [:value] * 8, Array.new(8) { Thread.new { once.value } }.map(&:value)
    assert_equal 1, calls.size
  end

  def test_a_nil_value_is_still_worked_out_once
    calls = 0
    once = Giraffe::Once.new { calls += 1; nil }
    2.times { assert_nil once.value }
    assert_equal 1, calls
  end

  def test_only_a_failure_worth_keeping_is_kept
    assert_equal 1, tries(Kept)
    assert_equal 2, tries(Passing)
  end

  private def tries(error)
    calls = 0
    once = Giraffe::Once.new(keep: [Kept]) { calls += 1; raise error }
    2.times { assert_raises(error) { once.value } }
    calls
  end
end
