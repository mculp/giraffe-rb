# frozen_string_literal: true

require "json"
require_relative "kind_map"
require_relative "../store"
require_relative "sqlite_database"

module Giraffe
  module Backends
    # One row per run, pinned to its contract versions, and one append-only row per record.
    class Sqlite
      Error = PrGraph::Store::Error
      BUSY_TIMEOUT_MS = 10_000
      SCHEMA = [
        "CREATE TABLE IF NOT EXISTS runs (run_id TEXT PRIMARY KEY, ticket TEXT, kind_map TEXT NOT NULL)",
        "CREATE TABLE IF NOT EXISTS records (id INTEGER PRIMARY KEY AUTOINCREMENT, run_id TEXT NOT NULL, " \
        "kind TEXT NOT NULL, content TEXT NOT NULL, precedence, correlation)",
        "CREATE INDEX IF NOT EXISTS records_by_run_kind ON records (run_id, kind, id)"
      ].freeze
      INSERT_RUN = "INSERT OR IGNORE INTO runs (run_id, ticket, kind_map) VALUES (?, ?, ?)"
      INSERT_RECORD = "INSERT INTO records (run_id, kind, content, precedence, correlation) VALUES (?, ?, ?, ?, ?)"

      def self.mirror(settings, run_id:, ticket:)
        new(path: settings.fetch("database"), run_id: run_id, ticket: ticket, creating: true)
      end

      def self.reader(settings, run_id:, ticket:, sleeper: nil)
        new(path: settings.fetch("database"), run_id: run_id, ticket: ticket, creating: false)
      end

      def initialize(path:, run_id:, ticket:, creating:)
        @path, @run_id, @ticket, @creating = path, run_id, ticket, creating
        @database = SqliteDatabase.new(path, writable: creating)
      end

      def open!
        create if creating
        check_pin
        self
      end

      def commit(kind:, content:, precedence:, correlation:)
        database.write do |db|
          db.execute(INSERT_RECORD, [run_id, kind, JSON.generate(content), precedence, correlation])
          db.last_insert_row_id.to_s
        end
      end

      def contents(kind)
        return [] unless database.tables?
        database.query do |db|
          db.execute("SELECT content FROM records WHERE run_id = ? AND kind = ? ORDER BY id", [run_id, kind]).map { |(text)| JSON.parse(text) }
        end
      end

      def holds_run?
        return false unless database.tables?
        stored = stored_map
        return false unless stored
        validate_pin(stored)
        true
      end

      def to_s = path
      def settings = {"backend" => "sqlite", "database" => path}

      private

      attr_reader :path, :run_id, :ticket, :creating, :database

      def create
        database.write do |db|
          SCHEMA.each { |sql| db.execute(sql) }
          db.execute(INSERT_RUN, [run_id, ticket, JSON.generate(KindMap.current)])
        end
      end

      def stored_map
        database.query { |db| db.get_first_value("SELECT kind_map FROM runs WHERE run_id = ?", [run_id]) }
      end

      def check_pin
        stored = stored_map
        validate_pin(stored) if stored
      end

      def validate_pin(stored)
        map = JSON.parse(stored)
        current = KindMap.current
        raise Error, KindMap::MISMATCH unless map == current || KindMap.pre_activity?(map, current)
      end
    end
  end
end
