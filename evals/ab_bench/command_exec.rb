# frozen_string_literal: true

require "open3"

module GiraffeAbBench
  # Runs child processes in their own process group with a wall-clock timeout and safe reaping.
  class CommandExec
    Result = Data.define(:stdout, :stderr, :status, :timed_out, :wall_seconds)

    def capture(argv, cwd:, env: {}, options: {})
      started = monotonic
      run_process(argv, cwd: cwd, env: env, options: options.merge(started: started))
    end

    private

    def run_process(argv, cwd:, env:, options:)
      Open3.popen3(env, *argv, chdir: cwd, pgroup: true) do |stdin, stdout, stderr, wait|
        feed_input(stdin: stdin, input: options[:input])
        readers = [stdout, stderr].map { |io| Thread.new { io.read.to_s.scrub } }
        build_result(streams: [readers, wait], timed_out: await_exit(wait, timeout: options.fetch(:timeout, 180)), started: options[:started])
      end
    end

    def feed_input(stdin:, input:)
      stdin.write(input) if input
      stdin.close
    end

    def await_exit(wait, timeout:)
      return false if wait.join(timeout)
      terminate_group(wait.pid)
      wait.join(5)
      true
    end

    def terminate_group(pid)
      Process.kill("-TERM", pid)
      sleep 0.2
      Process.kill("-KILL", pid)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end

    def build_result(streams:, timed_out:, started:)
      readers, wait = streams
      out, err = readers.map(&:value)
      code = timed_out ? 124 : wait.value.exitstatus
      Result.new(stdout: out, stderr: err, status: code, timed_out: timed_out, wall_seconds: (monotonic - started).round(3))
    end

    def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end
