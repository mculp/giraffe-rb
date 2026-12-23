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
        rows = journal.read(file)
        append_next(file, rows: rows, previous: rows.last, count: rows.length) { |snapshot| yield(snapshot) }
      end
    end

    private

    attr_reader :path, :journal

    def append_next(file, rows:, previous:, count:)
      content = yield(rows)
      write_row(file, content: content, previous: previous, count: count) if content
      content
    end

    def with_file(mode, lock:)
      File.open(path, mode, 0o600) { |file| locked(file, lock: lock) { yield file } }
    rescue JSON::ParserError
      raise Error, DAMAGED
    end

    def locked(file, lock:)
      file.flock(lock)
      yield
    end

    def write_row(file, content:, previous:, count:)
      encoded = encode_row(content, previous: previous, count: count)
      LocalSyncFile.flush(file, text: encoded + "\n")
      journal.record(file, row: content)
    end

    def encode_row(content, previous:, count:)
      full_json = JSON.generate(content)
      reason = PrGraph::ContentScan.violation(content, full_json)
      raise UnstorableContent, "state was not stored: #{reason}" if reason
      StateDelta.serialize(content, full_json: full_json, previous: previous, count: count)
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
