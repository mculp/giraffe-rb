# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require_relative "../errors"

module Giraffe
  # A local, at-most-once command. Claim before any side effect. Lost replies
  # rediscover the same run. Never silently repeat work after an interrupted claim.
  class Request
    Authority = Data.define(:actor, :id, :revision)

    attr_reader :id

    def initialize(directory, id:, payload:)
      @id = id
      return unless id
      raise Error, "invalid request ID" unless id.match?(/\A[a-zA-Z0-9_-]{1,128}\z/)
      @receipt_path = File.join(directory, ".requests", Digest::SHA256.hexdigest(id))
      @payload_digest = Digest::SHA256.hexdigest(JSON.generate(payload))
    end

    # `admit` checks state-dependent preconditions for a new request only, after any replay check and before the claim,
    # so a refusal neither blocks a replay nor burns the request id.
    def once(run_id, admit: nil)
      return admitted(admit) { yield(run_id) } unless id
      locked { |file| fresh_or_replay(file, run_id: run_id, admit: admit) { yield(run_id) } }
    end

    private

    attr_reader :receipt_path, :payload_digest

    def admitted(admit)
      admit&.call
      yield
    end

    def fresh_or_replay(file, run_id:, admit:, &block)
      return replay(file) unless file.size.zero?
      admitted(admit) { claim(file, run_id: run_id, &block) }
    end

    def ensure_directory
      dir = File.dirname(receipt_path)
      FileUtils.mkdir_p(dir, mode: 0o700)
      raise Error, "unsafe request directory" if File.symlink?(dir)
    end

    def open_receipt(&block)
      ensure_directory
      flags = File::RDWR | File::CREAT | File::NOFOLLOW | File::NONBLOCK
      File.open(receipt_path, flags, 0o600, &block)
    end

    def locked
      open_receipt do |file|
        raise Error, "unsafe request receipt" unless file.stat.file? && file.stat.nlink == 1
        file.flock(File::LOCK_EX)
        yield(file)
      end
    end

    def claim(file, run_id:)
      record(file, line: "#{payload_digest} #{run_id}")
      result = yield
      record(file, line: "accepted")
      result
    end

    def record(file, line:)
      file.puts(line)
      file.flush
      file.fsync
    end

    def replay(file)
      digest, run_id = file.readline.split
      raise Error, "damaged request receipt" unless PrGraph::EventLog::UUID.match?(run_id)
      raise Error, "request ID already used for a different command" unless digest == payload_digest
      raise Error, "request interrupted; inspect run #{run_id} before retrying" unless file.gets == "accepted\n"
      run_id
    end
  end
end
