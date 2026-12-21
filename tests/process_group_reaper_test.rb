# frozen_string_literal: true

require "minitest/autorun"
require "minitest/mock"
require "tmpdir"
require "fileutils"
require "rbconfig"
require_relative "../lib/pr_graph/records/process_group"

class ProcessGroupReaperTest < Minitest::Test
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

  def test_snapshot_parses_real_ps_rows
    skip "ps unavailable" if PrGraph::ProcessGroup.snapshot.empty?
    assert_includes PrGraph::ProcessGroup.snapshot.map(&:first), Process.pid
  end

  def test_reaper_walks_descendants_and_their_groups
    table = [[10, 1, 10], [11, 10, 11], [12, 11, 12], [13, 12, 11], [20, 1, 20], [11, 13, 11]]
    targets = PrGraph::ProcessGroup::Reaper.new(10, table: table).targets
    assert_equal [-10, -11, 11, -12, 12, 13, 10], targets
  end

  def test_reaper_never_targets_caller_or_init
    table = [[10, 1, 10], [Process.pid, 10, Process.getpgrp], [1, 10, 1]]
    targets = PrGraph::ProcessGroup::Reaper.new(10, table: table).targets
    assert_equal [-10, 10], targets
  end

  def test_terminate_falls_back_to_the_group_when_ps_is_empty
    child = spawn_ruby("sleep 30")
    PrGraph::ProcessGroup.stub(:snapshot, []) { PrGraph::ProcessGroup.terminate(child) }
    assert wait_until(3) { Process.waitpid(child, Process::WNOHANG) }
  end

  def test_terminate_reaps_grandchild_in_new_session
    skip "ps unavailable" if PrGraph::ProcessGroup.snapshot.empty?
    child, grandchild = start_tree(File.join(dir, "gpid"))
    PrGraph::ProcessGroup.terminate(child)
    wait_until(3) { Process.waitpid(child, Process::WNOHANG) }
    assert_gone(grandchild)
  end

  def test_terminate_ignores_unsafe_targets
    done = spawn_ruby("exit 0")
    Process.wait(done)
    [nil, 0, -1, 1, Process.pid, done].each { |target| PrGraph::ProcessGroup.terminate(target) }
    assert alive?(Process.pid)
  end

  def test_terminate_returns_promptly
    child = spawn_ruby("sleep 30")
    started = now
    PrGraph::ProcessGroup.terminate(child)
    assert_operator now - started, :<, 3
  end

  private

  def dir = @dir ||= Dir.mktmpdir("reaper")

  def spawned = @spawned ||= []

  def spawn_ruby(code, *args)
    pid = Process.spawn(RbConfig.ruby, "-e", code, *args, pgroup: true)
    spawned << pid
    pid
  end

  def start_tree(pid_file)
    child = spawn_ruby(CHILD_CODE, pid_file)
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
