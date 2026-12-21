# frozen_string_literal: true

require "minitest/autorun"
require "minitest/mock"
require "tmpdir"
require "fileutils"
require "open3"
require "rbconfig"
require_relative "../lib/pr_graph/records/process_group"

module ReaperHelpers
  private

  def dir = @dir ||= Dir.mktmpdir("reaper")

  def snapshot_with(out, success:)
    status = Struct.new(:success?).new(success)
    Open3.stub(:capture2, [out, status]) { PrGraph::ProcessGroup.snapshot }
  end

  def spawned = @spawned ||= []

  def spawn_ruby(code, *args)
    pid = Process.spawn(RbConfig.ruby, "-e", code, *args, pgroup: true)
    spawned << pid
    pid
  end

  def start_tree(pid_file, code: ProcessGroupReaperTest::CHILD_CODE)
    child = spawn_ruby(code, pid_file)
    assert wait_until(5) { File.exist?(pid_file) }, "grandchild did not start"
    grandchild = File.read(pid_file).to_i
    spawned << grandchild
    [child, grandchild]
  end

  def assert_gone(*pids)
    pids.each { |pid| assert wait_until(3) { !alive?(pid) }, "pid #{pid} survived" }
  end

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  def wait_until(limit)
    deadline = now + limit
    sleep 0.02 until (done = yield) || now > deadline
    done
  end

  def alive?(pid)
    Process.kill(0, pid) == 1
  rescue Errno::ESRCH
    false
  end

  def force_kill(pid)
    Process.kill("KILL", pid) if pid.is_a?(Integer) && pid > 1
  rescue Errno::ESRCH, Errno::EPERM
    nil
  end
end

class ProcessGroupReaperTest < Minitest::Test
  include ReaperHelpers

  CHILD_CODE = <<~'RUBY'
    pid_file = ARGV.first
    gp = fork do
      Process.setsid
      File.write("#{pid_file}.tmp", Process.pid.to_s)
      File.rename("#{pid_file}.tmp", pid_file)
      sleep 30
    end
    Process.detach(gp)
    sleep 30
  RUBY

  SAME_GROUP_CODE = <<~'RUBY'
    pid_file = ARGV.first
    mate = fork do
      File.write("#{pid_file}.tmp", Process.pid.to_s)
      File.rename("#{pid_file}.tmp", pid_file)
      sleep 30
    end
    Process.detach(mate)
    sleep 30
  RUBY

  def teardown
    spawned.each do |pid|
      force_kill(pid)
      Process.waitpid(pid, Process::WNOHANG) rescue nil # rubocop:disable Style/RescueModifier
    end
    FileUtils.remove_entry(dir)
  end

  def test_snapshot_parses_ps_rows_and_ignores_failures
    assert_equal [[10, 1, 10], [11, 10, 11]], snapshot_with("  10   1  10\nnoise\n 11 10 11\n", success: true)
    assert_empty snapshot_with("10 1 10\n", success: false)
  end

  def test_reaper_walks_descendants_and_their_groups
    table = [[10, 1, 10], [11, 10, 11], [12, 11, 12], [13, 12, 11], [20, 1, 20], [11, 13, 11]]
    targets = PrGraph::ProcessGroup::Reaper.new(10, table: table).targets
    assert_equal [-10, -11, 11, -12, 12, 13, 10], targets
  end

  def test_reaper_never_targets_caller_or_init
    table = [[10, 1, 10], [Process.pid, 10, 55_555], [3000, 10, 77_777], [1, 10, 1]]
    targets = Process.stub(:getpgrp, 77_777) { PrGraph::ProcessGroup::Reaper.new(10, table: table).targets }
    assert_equal [-10, -55_555, 3000, 10], targets
  end

  def test_terminate_falls_back_to_the_group_when_ps_is_empty
    child, mate = start_tree(File.join(dir, "mate"), code: SAME_GROUP_CODE)
    started = now
    PrGraph::ProcessGroup.stub(:snapshot, []) { PrGraph::ProcessGroup.terminate(child) }
    assert_operator now - started, :<, 3
    assert_gone(mate)
  end

  def test_terminate_reaps_a_descendant_whose_group_is_not_signalable
    child, grandchild = start_tree(File.join(dir, "gpid"))
    table = [[child, Process.pid, child], [grandchild, child, Process.getpgrp]]
    PrGraph::ProcessGroup.stub(:snapshot, table) { PrGraph::ProcessGroup.terminate(child) }
    wait_until(3) { Process.waitpid(child, Process::WNOHANG) }
    assert_gone(grandchild)
  end

  def test_real_ps_snapshot_sees_the_live_process_tree
    skip "ps is unavailable" if PrGraph::ProcessGroup.snapshot.empty?
    child, grandchild = start_tree(File.join(dir, "gpid"))
    rows = PrGraph::ProcessGroup.snapshot.to_h { |pid, ppid, pgid| [pid, [ppid, pgid]] }
    assert_equal [Process.pid, child], rows.fetch(child)
    assert_equal [child, grandchild], rows.fetch(grandchild)
  end

  def test_terminate_reaps_setsid_grandchild_using_the_real_ps
    skip "ps is unavailable" if PrGraph::ProcessGroup.snapshot.empty?
    child, grandchild = start_tree(File.join(dir, "gpid"))
    PrGraph::ProcessGroup.terminate(child)
    wait_until(3) { Process.waitpid(child, Process::WNOHANG) }
    assert_gone(grandchild)
  end

  def test_snapshot_asks_ps_for_pid_ppid_and_pgid_in_that_order
    ok = Struct.new(:success?).new(true)
    fake = ->(*argv, **) { argv == %w[ps -eo pid=,ppid=,pgid=] ? ["  7  3  5\n", ok] : ["", ok] }
    assert_equal [[7, 3, 5]], Open3.stub(:capture2, fake) { PrGraph::ProcessGroup.snapshot }
  end

  def test_terminate_ignores_unsafe_targets
    done = spawn_ruby("exit 0")
    Process.wait(done)
    [nil, 0, -1, 1, Process.pid, done].each { |target| PrGraph::ProcessGroup.terminate(target) }
    assert alive?(Process.pid)
  end
end
