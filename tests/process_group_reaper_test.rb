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

  def start_tree(pid_file)
    child = spawn_ruby(ProcessGroupReaperTest::CHILD_CODE, pid_file)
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

  def record_kills
    sent = []
    Process.stub(:kill, ->(sig, target) { sent << [sig, target] }) { yield }
    sent
  end
end

class ProcessGroupReaperTest < Minitest::Test
  include ReaperHelpers

  T1 = "Sun Dec 20 22:00:00 2026"
  T2 = "Sun Dec 20 22:00:01 2026"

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

  def teardown
    spawned.each do |pid|
      force_kill(pid)
      Process.waitpid(pid, Process::WNOHANG) rescue nil # rubocop:disable Style/RescueModifier
    end
    FileUtils.remove_entry(dir)
  end

  def test_snapshot_parses_ps_rows_and_ignores_failures
    raw = "  10   1  10 #{T1}\nnoise\n 11 10 11 #{T2}\n"
    assert_equal [[10, 1, 10, T1], [11, 10, 11, T2]], snapshot_with(raw, success: true)
    assert_empty snapshot_with("10 1 10 #{T1}\n", success: false)
  end

  def test_reaper_walks_descendants_and_their_groups
    table = [[10, 1, 10, T1], [11, 10, 11, T1], [12, 11, 12, T1],
             [13, 12, 11, T1], [20, 1, 20, T1], [11, 13, 11, T1]]
    targets = PrGraph::ProcessGroup::Reaper.new(10, table: table).targets
    assert_equal [-10, -11, 11, -12, 12, 13, 10], targets
  end

  def test_reaper_never_targets_caller_or_init
    table = [[10, 1, 10, T1], [Process.pid, 10, Process.getpgrp, T1], [1, 10, 1, T1]]
    targets = PrGraph::ProcessGroup::Reaper.new(10, table: table).targets
    assert_equal [-10, 10], targets
  end

  def test_reaper_skips_direct_root_and_descendants_when_root_missing
    table = [[11, 10, 11, T1]]
    assert_equal [-10], PrGraph::ProcessGroup::Reaper.new(10, table: table).targets
  end

  def test_reaper_skips_recycled_pids_on_kill_pass
    reaper = PrGraph::ProcessGroup::Reaper.new(10, table: [[10, 1, 10, T1], [11, 10, 11, T1], [12, 10, 12, T1]])
    after = [[10, 1, 10, T1], [11, 10, 11, T2], [12, 10, 12, T1]]
    sent = record_kills { reaper.signal("KILL", check: after) }
    assert_equal [["KILL", -10], ["KILL", -12], ["KILL", 12], ["KILL", 10]], sent
  end

  def test_reaper_kills_group_with_reparented_member_after_launcher_exits
    reaper = PrGraph::ProcessGroup::Reaper.new(10, table: [[10, 1, 10, T1], [120, 10, 120, T1], [122, 1, 120, T1]])
    after = [[10, 1, 10, T1], [122, 1, 120, T1]]
    sent = record_kills { reaper.signal("KILL", check: after) }
    assert_equal [["KILL", -10], ["KILL", -120], ["KILL", 10]], sent
  end

  def test_reaped_terminate_signals_only_group_without_ps
    calls = []
    sent = PrGraph::ProcessGroup.stub(:snapshot, -> { [].tap { calls << true } }) do
      record_kills { PrGraph::ProcessGroup.terminate(4242, reaped: true) }
    end
    assert_equal [0, [["TERM", -4242], ["KILL", -4242]]], [calls.size, sent]
  end

  def test_terminate_falls_back_to_the_group_when_ps_is_empty
    child = spawn_ruby("mate = fork { sleep 30 }; Process.detach(mate); sleep 30")
    started = now
    PrGraph::ProcessGroup.stub(:snapshot, []) { PrGraph::ProcessGroup.terminate(child) }
    assert_operator now - started, :<, 3
    assert wait_until(3) { Process.waitpid(child, Process::WNOHANG) }
  end

  def test_terminate_reaps_a_descendant_whose_group_is_not_signalable
    child, grandchild = start_tree(File.join(dir, "gpid"))
    table = [[child, Process.pid, child, T1], [grandchild, child, Process.getpgrp, T1]]
    PrGraph::ProcessGroup.stub(:snapshot, table) { PrGraph::ProcessGroup.terminate(child) }
    wait_until(3) { Process.waitpid(child, Process::WNOHANG) }
    assert_gone(grandchild)
  end

  def test_real_ps_snapshot_sees_the_live_process_tree
    skip "ps is unavailable" if PrGraph::ProcessGroup.snapshot.empty?
    child, grandchild = start_tree(File.join(dir, "gpid"))
    rows = PrGraph::ProcessGroup.snapshot.to_h { |pid, ppid, pgid, start| [pid, [ppid, pgid, start]] }
    assert_equal [[Process.pid, child], [child, grandchild]], [rows.fetch(child)[0, 2], rows.fetch(grandchild)[0, 2]]
    refute_empty rows.fetch(child)[2].to_s
  end

  def test_terminate_reaps_setsid_grandchild_using_the_real_ps
    skip "ps is unavailable" if PrGraph::ProcessGroup.snapshot.empty?
    child, grandchild = start_tree(File.join(dir, "gpid"))
    PrGraph::ProcessGroup.terminate(child)
    wait_until(3) { Process.waitpid(child, Process::WNOHANG) }
    assert_gone(grandchild)
  end

  def test_snapshot_asks_ps_for_pid_ppid_pgid_and_lstart
    ok = Struct.new(:success?).new(true)
    fake = ->(*argv, **) { argv == %w[ps -eo pid=,ppid=,pgid=,lstart=] ? ["  7  3  5 #{T1}\n", ok] : ["", ok] }
    assert_equal [[7, 3, 5, T1]], Open3.stub(:capture2, fake) { PrGraph::ProcessGroup.snapshot }
  end

  def test_terminate_ignores_unsafe_targets
    done = spawn_ruby("exit 0")
    Process.wait(done)
    [nil, 0, -1, 1, Process.pid, done].each { |target| PrGraph::ProcessGroup.terminate(target) }
    assert alive?(Process.pid)
  end
end
