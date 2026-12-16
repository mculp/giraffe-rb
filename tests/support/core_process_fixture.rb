# frozen_string_literal: true

module CoreProcessFixture
  ROOT = File.expand_path("../..", __dir__)

  private

  def pid_alive?(pid)
    !!Process.kill(0, pid)
  rescue Errno::ESRCH
    false
  rescue Errno::EPERM
    true
  end

  def wait_for_file(path, timeout: 5.0)
    content = poll_until(timeout: timeout) { ready_file(path) }
    content || flunk("timed out waiting for #{path}")
  end

  def ready_file(path)
    return unless File.exist?(path)
    content = File.read(path).strip
    content unless content.empty?
  end

  def poll_until(timeout:, &condition)
    poll_before(Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout, &condition)
  end

  def poll_before(deadline)
    loop do
      result = yield
      return result if result || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
      sleep 0.02
    end
  end

  def wait_until_dead(pid, timeout: 2.0)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    while pid_alive?(pid) && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      sleep 0.02
    end
  end

  def write_executable(path, body:)
    File.write(path, body)
    File.chmod(0o755, path)
    path
  end
end
