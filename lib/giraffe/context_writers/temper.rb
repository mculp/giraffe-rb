# frozen_string_literal: true

require "json"
require "tempfile"
require_relative "../../../scripts/temper_cli"

module Giraffe
  module ContextWriters
    # Notes as research resources in one Temper context. The key is kept in the open metadata, which is how a later
    # write, from any machine, finds the note to update.
    class Temper
      KEYS = %w[context].freeze
      KEY_FIELD = "giraffe_note"
      TAG = "giraffe-implementation"

      def self.validate!(settings)
        return if settings["context"].to_s.match?(PrGraph::TemperCli::CONTEXT_REF)
        raise Error, "context_writer context must be a Temper context ref (@owner/slug, +team/slug, or a UUID)"
      end

      def initialize(settings, cli: PrGraph::TemperCli.new, **)
        @context, @cli = settings.fetch("context"), cli
      end

      def write(note)
        existing = find(note.key)
        with_body(note.body) { |path| save(note, existing: existing, fields: ["--body", "@#{path}", "--open-meta", metadata(note)]) }
      rescue PrGraph::TemperCli::Error => error
        raise Error, "Temper did not take the implementation note: #{error.message}"
      end

      private

      attr_reader :context, :cli

      def find(key)
        rows = cli.call("resource", "list", "--context", context, "--type", "research", "--all", "--with", "open-meta").fetch("rows")
        rows.find { |row| row.dig("open_meta", KEY_FIELD) == key }&.fetch("id")
      end

      def save(note, existing:, fields:)
        return {"ref" => existing}.tap { cli.call("resource", "update", existing, *fields) } if existing
        {"ref" => cli.call("resource", "create", "--type", "research", "--context", context, "--title", note.title, *fields).fetch("id")}
      end

      def metadata(note) = JSON.generate(note.metadata.merge("tags" => [TAG], KEY_FIELD => note.key))

      def with_body(text)
        Tempfile.create("giraffe-context-note") do |file|
          file.write(text)
          file.flush
          yield file.path
        end
      end
    end
  end
end
