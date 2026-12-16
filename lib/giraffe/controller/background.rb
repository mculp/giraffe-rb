# frozen_string_literal: true

require "rbconfig"
require "io/wait"
require_relative "../harness"
require_relative "../completion"

module Giraffe
  # The CLI waits for ownership of the writer lock, never for a model call.
  # Use a clean Ruby process so no caller's sockets, threads or locks are inherited.
  class Background
    def self.launch(run, revision, initial:)
      # The pause after a failed handoff invalidates a late writer's claim too.
      handoff(run, revision || run.state.fetch("revision"))
    rescue StandardError => error
      pause_unclaimed(run, error) if initial
      raise
    end

    def self.handoff(run, revision)
      IO.pipe do |reader, writer|
        spawn_writer(run.path, revision, writer)
        writer.close
        acknowledge(reader)
      end
    end

    # A failure before the writer takes ownership must remain discoverable.
    # Never overwrite a concurrent writer, cancellation, or newer revision.
    def self.pause_unclaimed(run, error)
      run.lock(expected_revision: run.state["revision"]) do
        run.update(status: "paused", error: PrGraph::ContentScan.redact(error.message))
      end
    rescue Error
      nil
    end

    def self.spawn_writer(path, revision, writer)
      args = [RbConfig.ruby, __FILE__, path, revision.to_s]
      log = File.open(File.join(File.dirname(path), "background.log"), File::WRONLY | File::CREAT | File::APPEND, 0o600)
      Process.detach(Process.spawn(*args, 3 => writer, in: File::NULL, out: log, err: log, close_others: true))
    ensure
      log&.close
    end

    def self.acknowledge(reader)
      raise Error, "background startup timed out; inspect status before retrying" unless reader.wait_readable(15)
      message = reader.gets&.chomp
      raise Error, message || "background process exited before taking the writer lock" unless message == "ready"
    end

    def initialize(channel)
      @channel = channel
      @channel.sync = true
    end

    def execute(path, expected)
      Process.setsid
      run = Run.load(path)
      announce(run.reload!, harness(run, expected))
    rescue StandardError => error
      fail_launch(error)
    end

    def harness(run, expected) = Harness.new(run).run(expected_revision: expected) { notify("ready") }

    def fail_launch(error)
      notify(PrGraph::ContentScan.redact(error.message)) unless @channel.closed?
      raise error
    end

    private

    def announce(run, state)
      return unless state["status"] == "delivered"
      completion = Completion.new(run)
      completion.record
      completion.lines.each { |line| warn line }
    end

    def notify(message)
      @channel.puts(message)
    rescue Errno::EPIPE
      raise Error, "background launcher disconnected before handoff" if message == "ready"
    ensure
      @channel.close
    end
  end
end

if $PROGRAM_NAME == __FILE__
  Giraffe::Background.new(IO.for_fd(3, "w")).execute(ARGV[0], ARGV[1].empty? ? nil : Integer(ARGV[1]))
end
