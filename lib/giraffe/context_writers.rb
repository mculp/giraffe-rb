# frozen_string_literal: true

require_relative "errors"

module Giraffe
  # Where a run's implementation notes go, chosen by the repository's context_writer. A writer answers write(note) with
  # what it wrote, naming it under "ref", and writes a key it has seen before to the same place.
  module ContextWriters
    Note = Data.define(:key, :title, :body, :metadata)

    def self.for(config, cwd:)
      settings = config.fetch("context_writer") { raise Error, "context_writer is not configured" }
      validate!(settings)
      type(settings).new(settings, cwd: cwd)
    end

    def self.validate!(settings)
      raise Error, "context_writer must be an object" unless settings.is_a?(Hash)
      writer = type(settings)
      unknown = settings.keys - ["type", *writer::KEYS]
      raise Error, "unknown context_writer key(s): #{unknown.join(', ')}" if unknown.any?
      writer.validate!(settings)
    end

    def self.type(settings)
      TYPES.fetch(settings["type"]) { raise Error, "context_writer type must be #{TYPES.keys.join(' or ')}" }
    end
    private_class_method :type
  end
end

require_relative "context_writers/command"
require_relative "context_writers/temper"

module Giraffe
  module ContextWriters
    TYPES = {"temper" => Temper, "command" => Command}.freeze
  end
end
