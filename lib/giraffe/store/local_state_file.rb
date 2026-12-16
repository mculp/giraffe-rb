# frozen_string_literal: true

module Giraffe
  RunFiles = Data.define(:event_path, :suffix) do
    def path = event_path.sub(/\.jsonl\z/, suffix)
  end

  class LocalStateFile
    DAMAGED = "local state journal is damaged; recover from the last mirrored checkpoint"

    def initialize(event_path, journal: StateJournal.new)
      @path = RunFiles.new(event_path, ".state.jsonl").path
      @journal = journal
    end

    def read
      with_file(File::RDONLY, lock: File::LOCK_SH) do |file|
        rows = journal.read(file)
        block_given? ? yield(rows) : rows
      end
    end

    def append
      with_file(File::RDWR | File::CREAT | File::APPEND, lock: File::LOCK_EX) do |file|
        content = yield(journal.read(file))
        write_row(file, content: content) if content
        content
      end
    end

    private

    attr_reader :path, :journal

    def with_file(mode, lock:)
      File.open(path, mode, 0o600) { |file| locked(file, lock: lock) { yield file } }
    rescue JSON::ParserError
      raise Error, DAMAGED
    end

    def locked(file, lock:)
      file.flock(lock)
      yield
    end

    def write_row(file, content:)
      json = JSON.generate(content)
      reason = PrGraph::ContentScan.violation(content, json)
      raise UnstorableContent, "state was not stored: #{reason}" if reason
      LocalSyncFile.flush(file, text: json + "\n")
      journal.record(file, row: content)
    end
  end

  class LocalSyncFile
    def self.flush(file, text:)
      file.write(text)
      file.flush
      file.fsync
    end

    def initialize(event_path)
      @path = RunFiles.new(event_path, ".sync.json").path
    end

    def read(default:)
      File.exist?(path) ? JSON.parse(File.read(path, encoding: Encoding::UTF_8)) : default
    end

    def write(status)
      temporary = "#{path}.tmp"
      File.open(temporary, "w", 0o600) { |file| self.class.flush(file, text: JSON.generate(status)) }
      File.rename(temporary, path)
      status
    end

    private

    attr_reader :path
  end
end
