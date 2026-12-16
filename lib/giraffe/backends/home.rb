# frozen_string_literal: true

require_relative "../errors"

module Giraffe
  module Backends
    class Home
      def self.from(context: nil, database: nil)
        raise Error, "restore takes either --context REF or --database PATH, not both" if context && database
        raise Error, "restore needs --context REF or --database PATH" unless context || database

        context ? new("temper", key: "context", place: context) : new("sqlite", key: "database", place: File.expand_path(database))
      end

      def self.for(settings)
        settings ||= {}
        return new("temper", key: "context", place: settings["context"]) unless Backends.name_for(settings) == "sqlite"
        database = settings["database"]
        new("sqlite", key: "database", place: database && File.expand_path(database))
      end

      def initialize(backend, key:, place:)
        @backend = backend
        @key = key
        @place = place
      end
      private_class_method :new

      def settings = {"backend" => backend, key => place}

      def named_by?(frozen)
        frozen ||= {}
        Backends.name_for(frozen) == backend && frozen[key] == place
      end

      private

      attr_reader :backend, :key, :place
    end
  end
end
