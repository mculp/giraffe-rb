# frozen_string_literal: true

require "fileutils"
require "json"

module PrGraph
  module Logs
    JournalFormat = Data.define(:empty, :torn, :legacy, :malformed, :error)
    RunIdentity = Data.define(:run_id, :session)
    JournalPaths = Data.define(:path, :execution_path)
    JournalAppend = Data.define(:path, :rows)

    ContractFile = Data.define(:path, :label, :error) do
      def read
        JSON.parse(File.read(path))
      rescue JSON::ParserError => problem
        raise error, "invalid #{label} contract: #{problem.message}"
      end
    end

    class JournalFile
      def initialize(path, format:, directory_mode: nil)
        @path, @format, @directory_mode = path, format, directory_mode
      end

      def read(allow_empty: false)
        return [] if allow_empty && !File.exist?(path)

        read_text(File.binread(path), allow_empty: allow_empty)
      end

      def append(events)
        File.open(path, File::WRONLY | File::CREAT | File::APPEND, 0o600) do |file|
          events.each { |event| file.puts(JSON.generate(event)) }
          file.flush
          file.fsync
        end
      end

      def locked
        FileUtils.mkdir_p(File.dirname(path), mode: directory_mode)
        File.open("#{path}.lock", File::WRONLY | File::CREAT, 0o600) do |lock|
          lock.flock(File::LOCK_EX)
          yield
        end
      end

      private

      attr_reader :path, :format, :directory_mode

      def read_text(text, allow_empty:)
        return [] if allow_empty && text.empty?
        raise format.error, format.empty if text.empty?
        raise format.error, format.torn unless text.end_with?("\n")

        text.lines.map.with_index(1) { |line, number| parse(line, number: number) }
      end

      def parse(line, number:)
        event = JSON.parse(line)
        raise format.error, format.legacy % number unless event.key?("v")
        event
      rescue JSON::ParserError => error
        raise format.error, format.malformed % [number, error.message]
      end
    end

    EventEnvelope = Data.define(:version, :identity) do
      def stamp(payload, position:)
        payload.merge("v" => version, "run_id" => identity.run_id, "seq" => position,
                      "ts" => Time.now.utc.iso8601(6), "session" => identity.session)
      end

      def additions(payloads, after:)
        payloads.map.with_index(after + 1) { |payload, position| stamp(payload, position: position) }
      end
    end
  end
end
