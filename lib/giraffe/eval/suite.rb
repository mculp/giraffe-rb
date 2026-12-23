# frozen_string_literal: true

require "json"
require_relative "../errors"
require_relative "task"

module Giraffe
  module Eval
    # The pinned tasks of one bench, read from a JSON file and held to their rules before anything is spent.
    class Suite
      def self.load(path) = new(JSON.parse(File.read(path, encoding: Encoding::UTF_8))).validate!
      def self.read(path)
        load(path)
      rescue JSON::ParserError, SystemCallError => e
        raise Error, "cannot read suite #{path}: #{e.message}"
      end

      def initialize(data) = @data = data

      def validate!
        raise Error, "suite version must be 1" unless data.is_a?(Hash) && data["version"] == 1
        raise Error, "suite needs a nonempty tasks array" unless data["tasks"].is_a?(Array) && data["tasks"].any?
        raise Error, "suite task ids must be unique" unless tasks.map(&:id).uniq.size == tasks.size
        self
      end

      def tasks
        @tasks ||= data["tasks"].map { |row| Task.from(row, defaults: data.fetch("defaults", {})) }
      end

      def select(ids)
        return tasks if ids.nil? || ids == ["all"]
        unknown = ids - tasks.map(&:id)
        raise Error, "unknown task id(s): #{unknown.join(', ')}" if unknown.any?
        tasks.select { |task| ids.include?(task.id) }
      end

      private

      attr_reader :data
    end
  end
end
