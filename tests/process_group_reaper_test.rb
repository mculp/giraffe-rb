# frozen_string_literal: true

require "minitest/autorun"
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

  def setup
    @spawned = []
    @dir = Dir.mktmpdir("reaper")
  end

  def teardown
    @spawned.each do |pid|
      force_kill(pid)
      reap(pid)
    end
    FileUtils.remove_entry(@dir)
  end

  def test_terminate_reaps_grandchild_in_new_session
    child, grandchild = start_tree(File.join(@dir, "gpid"))
    PrGraph::ProcessGroup.terminate(child)
    reap_within(child, 3)
    assert_gone(child, grandchild)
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

  def spawn_ruby(code, *args)
    pid = Process.spawn(RbConfig.ruby, "-e", code, *args, pgroup: true)
    @spawned << pid
    pid
  end

  def start_tree(pid_file)
    child = spawn_ruby(CHILD_CODE, pid_file)
    assert wait_until(5) { File.exist?(pid_file) }, "grandchild did not start"
    @spawned << File.read(pid_file).to_i
    [child, @spawned.last]
  end

  def assert_gone(*pids)
    pids.each { |pid| assert wait_until(3) { !alive?(pid) }, "pid #{pid} survived" }
  end

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  def reap_within(pid, limit) = wait_until(limit) { Process.waitpid(pid, Process::WNOHANG) }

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

  def reap(pid)
    Process.waitpid(pid, Process::WNOHANG)
  rescue Errno::ECHILD
    nil
  end
end
