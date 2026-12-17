# frozen_string_literal: true

require "json"
require "fileutils"
require_relative "../errors"
require_relative "tool_profile"

module Giraffe
  module Runners
    # Test runner. File writes are explicit fixture operations, never interpreted shell text.
    class Scripted
      attr_reader :calls

      def initialize(script, positions: {}, on_advance: ->(_) {})
        @script = script.is_a?(String) ? JSON.parse(File.read(script)) : script
        @calls = []
        @positions, @on_advance = positions.dup, on_advance
      end

      # A call is kept, and shown to an entry that answers for it, as the hash that tests read its fields from.
      def call(task)
        calls << (request = recorded(task))
        entry = resolve_entry(request)
        apply_writes(entry.fetch("writes", {}), request: request)
        {"output" => entry.fetch("output"), "usage" => {"cost_usd" => entry.fetch("cost_usd", 0.0), "turns" => 1}}
      end

      # A scripted call runs on no model.
      def model_for(_task) = nil

      private

      attr_reader :script, :positions, :on_advance

      def resolve_entry(request)
        entry = next_entry(request.fetch(:step))
        entry = entry.call(request) if entry.respond_to?(:call)
        raise entry if entry.is_a?(Exception)
        entry.key?("output") ? entry : {"output" => entry}
      end

      def next_entry(role)
        index = positions.fetch(role, 0)
        entry = script.fetch(role) { raise Error, "no scripted step #{role}" }[index]
        raise Error, "script exhausted for #{role}" unless entry
        advance(role, index: index)
        entry
      end

      def advance(role, index:)
        positions[role] = index + 1
        on_advance.call(positions.dup)
      end

      def apply_writes(writes, request:)
        writes.each { |relative, content| write_fixture(relative: relative, content: content, request: request) }
      end

      def write_fixture(relative:, content:, request:)
        raise Error, "fixture writes are allowed only for BUILD" unless request[:writable]
        path = safe_fixture_path(relative: relative, root: File.realpath(request.fetch(:cwd)))
        File.write(path, content)
      end

      def safe_fixture_path(relative:, root:)
        path = File.expand_path(relative, root)
        raise Error, "fixture write escapes its directory" unless path.start_with?("#{root}/") && !relative.split("/").include?(".git")
        FileUtils.mkdir_p(File.dirname(path))
        raise Error, "fixture write follows an escaping symlink" unless within_root?(File.realpath(File.dirname(path)), root: root)
        path
      end

      def within_root?(dir, root:) = dir == root || dir.start_with?("#{root}/")

      # A task that uses nothing more than reading or editing is kept as the six fields it always had.
      def recorded(task) = task.profile == ToolProfile::NONE ? task.to_h.except(:profile) : task.to_h
    end
  end
end
