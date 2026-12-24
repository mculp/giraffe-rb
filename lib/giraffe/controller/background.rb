# frozen_string_literal: true

require "rbconfig"
require "io/wait"
require_relative "../utf8"
require_relative "../harness"
require_relative "../completion"

module Giraffe
  # The CLI waits for the writer lock. A clean process leaves the caller's sockets, threads, and locks behind.
  class Background
    def self.launch_initial(run, revision:)
      launch(run, revision: revision)
    rescue StandardError => error
      pause_unclaimed(run, error: error)
      raise
    end

    def self.launch(run, revision:)
      handoff(run, revision: revision || run.state.fetch("revision"))
    end

    def self.handoff(run, revision:)
      IO.pipe do |reader, writer|
        spawn_writer(run.path, revision: revision, writer: writer)
        writer.close
        acknowledge(reader)
      end
    end

    # Pauses the run under an optimistic revision lock so a concurrent writer or cancellation is not overwritten.
    def self.pause_unclaimed(run, error:)
      run.lock(expected_revision: run.state["revision"]) do
        run.update(status: "paused", error: PrGraph::ContentScan.redact(error.message))
      end
    rescue Error
      nil
    end

    def self.spawn_writer(path, revision:, writer:)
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

    def self.run(args)
      path, revision = args
      new(IO.for_fd(3, "w")).execute(path, expected_revision: revision.empty? ? nil : Integer(revision))
    end
    private_class_method :handoff, :pause_unclaimed, :spawn_writer, :acknowledge

    def initialize(channel)
      @channel = channel
      channel.sync = true
    end

    def execute(path, expected_revision:)
      Process.setsid
      run = Run.load(path)
      announce(run.reload!, state: harness(run, expected_revision: expected_revision))
    rescue StandardError => error
      fail_launch(error)
    end

    private

    attr_reader :channel

    def harness(run, expected_revision:) = Harness.new(run).run(expected_revision: expected_revision) { notify("ready") }

    def fail_launch(error)
      notify(PrGraph::ContentScan.redact(error.message)) unless channel.closed?
      raise error
    end

    def announce(run, state:)
      return unless state["status"] == "delivered"
      completion = Completion.new(run)
      completion.record
      completion.lines.each { |line| warn line }
    end

    def notify(message)
      channel.puts(message)
    rescue Errno::EPIPE
      raise Error, "background launcher disconnected before handoff" if message == "ready"
    ensure
      channel.close
    end
  end
end

# This is a process of its own, so the CLI's UTF-8 setup does not reach it.
if $PROGRAM_NAME == __FILE__
  Giraffe::Utf8.configure!
  Giraffe::Background.run(Giraffe::Utf8.args(ARGV))
end
