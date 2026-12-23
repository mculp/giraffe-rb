# frozen_string_literal: true

require_relative "../fixtures/screens/fit_check"
require_relative "../../scripts/process_group"

# Has Chrome print a page's final DOM for the panel test and leaves none of it behind. Chrome leads its own process group,
# which is ended whether it finishes, times out or the test is interrupted. A test that is killed outright runs no
# cleanup, so a watcher holding the other end of a pipe ends the group and removes the profile when the test's end closes.
class PanelBrowser
  class Failed < StandardError; end

  POLL = 0.05
  # dash, the sh of most Linux systems, takes a group only after -s KILL, never after -KILL.
  WATCHER = 'read -r _ || { kill -s KILL -- "-$1"; sleep 0.2; rm -rf -- "$2"; }'

  def initialize(binary, directory:)
    @binary, @directory = binary, directory
  end

  def dump(flags, timeout:)
    pid = launch(flags)
    alive = watch(pid)
    await_dom(pid, timeout: timeout)
  ensure
    finish(pid, alive: alive) if pid
  end

  private

  attr_reader :binary, :directory

  def profile = File.join(directory, "profile")
  def output(name) = File.join(directory, "chrome.#{name}")
  def read(name) = File.read(output(name), encoding: "UTF-8")
  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  def launch(flags)
    Process.spawn(binary, "--user-data-dir=#{profile}", *flags, "--dump-dom", pgroup: true, in: File::NULL, out: output("out"), err: output("err"))
  end

  # The end to keep open while Chrome may run. No child inherits it.
  def watch(pid)
    reader, writer = IO.pipe
    Process.detach(Process.spawn("sh", "-c", WATCHER, "panel-browser", pid.to_s, profile, pgroup: true, in: reader, out: File::NULL, err: File::NULL))
    reader.close
    writer
  end

  # Chrome 149 can print the whole document on macOS and then never exit, so the document is the end, not the exit.
  def await_dom(pid, timeout:)
    deadline = now + timeout
    sleep POLL until printed? || Process.waitpid(pid, Process::WNOHANG) || (late = now >= deadline)
    return read("out") if printed?
    late ? raise(ScreenFit::TimeoutError, "Chrome timed out after #{timeout}s") : raise(Failed, read("err"))
  end

  def printed? = read("out").rstrip.end_with?("</html>")

  def finish(pid, alive:)
    PrGraph::ProcessGroup.terminate(pid)
    reap(pid)
    release(alive) if alive
  end

  def reap(pid)
    Process.wait(pid)
  rescue Errno::ECHILD
    nil
  end

  # A line tells the watcher that Chrome is already gone.
  def release(alive)
    alive.puts("done")
  rescue Errno::EPIPE
    nil
  ensure
    alive.close
  end
end
