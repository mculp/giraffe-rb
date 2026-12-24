# frozen_string_literal: true

require "fileutils"
require "open3"
require_relative "../../../scripts/process_group"
require_relative "../command"

module Giraffe
  module Eval
    # Runs a CLI child process while streaming stdout straight to a JSONL file and reaping its process group on exit or
    # timeout, or once its thread is stopped.
    class VanillaStream
      Request = Data.define(:argv, :cwd, :env, :input, :transcript_path, :timeout)
      POLL = 0.025
      STDERR_LIMIT = 65_536

      def call(request)
        FileUtils.mkdir_p(File.dirname(request.transcript_path))
        File.open(request.transcript_path, "wb") { |log| run_child(request, log: log) }
      end

      private

      def run_child(request, log:)
        opts = {chdir: request.cwd, unsetenv_others: true, pgroup: true}
        Open3.popen3(request.env, *request.argv, opts) do |stdin, stdout, stderr, waiter|
          supervise(waiter: waiter, pipes: {stdin: stdin, stdout: stdout, stderr: stderr},
                    context: {request: request, log: log, started: now})
        end
      end

      def supervise(waiter:, pipes:, context:)
        err_buf = +""
        workers = start_threads(pipes: pipes, context: context, err_buf: err_buf)
        result_hash(waiter, err_buf: err_buf, timed_out: await(waiter: waiter, workers: workers, deadline: context[:started] + context[:request].timeout))
      ensure
        cleanup(waiter: waiter, pipes: pipes, workers: workers)
      end

      def result_hash(waiter, err_buf:, timed_out:)
        {"status" => status_of(waiter, timed_out: timed_out), "stderr" => err_buf.force_encoding("UTF-8").scrub, "timed_out" => timed_out}
      end

      def cleanup(waiter:, pipes:, workers:)
        PrGraph::ProcessGroup.terminate(waiter.pid, reaped: !waiter.alive?)
        pipes.each_value { |io| io.close unless io.closed? }
        workers&.each { |thread| thread.join(0.2) }
      end

      def start_threads(pipes:, context:, err_buf:)
        [writer(pipes[:stdin], input: context[:request].input),
         reader(pipes[:stdout], log: context[:log]),
         err_reader(pipes[:stderr], err_buf: err_buf)]
      end

      def writer(io, input:)
        Thread.new { write_and_close(io, input: input) }
      end

      def write_and_close(io, input:)
        io.write(input) unless input.to_s.empty?
      rescue Errno::EPIPE, IOError
        nil
      ensure
        io.close unless io.closed?
      end

      def reader(io, log:)
        Thread.new { pump(io) { |chunk| log.write(chunk) && log.flush } }
      end

      def err_reader(io, err_buf:)
        Thread.new { pump(io) { |chunk| append_tail(err_buf, chunk: chunk) } }
      end

      def pump(io)
        loop { yield io.readpartial(8192) }
      rescue EOFError, IOError
        nil
      end

      def append_tail(buf, chunk:)
        buf << chunk
        buf.replace(buf.byteslice(-STDERR_LIMIT, STDERR_LIMIT)) if buf.bytesize > STDERR_LIMIT
      end

      def await(waiter:, workers:, deadline:)
        while now <= deadline
          pending = [waiter, *workers].find(&:alive?) || (return false)
          pause(pending)
        end
        true
      end

      # A session that nobody waits for any more would still pay for each turn it takes.
      def pause(pending)
        raise Cancelled, "run cancelled" if Command.stopped?
        pending.join(POLL)
      end

      def status_of(waiter, timed_out:)
        return 124 if timed_out
        waiter.value.exitstatus || 128 + waiter.value.termsig.to_i
      end

      def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
