# frozen_string_literal: true

module Giraffe
  module Backends
    class SqliteDatabase
      def initialize(path, writable:)
        require "sqlite3"
        @path, @writable = path, writable
      rescue LoadError
        raise Sqlite::Error, "the sqlite backend needs the sqlite3 gem: gem install sqlite3"
      end

      def query
        yield connection
      rescue SQLite3::Exception => error
        raise Sqlite::Error, "#{path}: #{error.message}"
      end

      # An immediate transaction takes a writer's lock before it starts changing rows.
      def write
        query { |db| db.transaction(:immediate) { yield db } }
      end

      def tables?
        return false if writable && !File.exist?(path)
        query { |db| db.get_first_value("SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name IN ('runs', 'records')") == 2 }
      end

      private

      attr_reader :path, :writable

      def connection = @connection ||= connect

      def connect
        raise Sqlite::Error, "#{path} does not exist" unless writable || File.exist?(path)
        SQLite3::Database.new(path, readonly: !writable).tap { |database| database.busy_timeout = Sqlite::BUSY_TIMEOUT_MS }
      end
    end
  end
end
