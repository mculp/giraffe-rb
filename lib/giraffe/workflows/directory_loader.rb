# frozen_string_literal: true

require "json"
require "yaml"
require_relative "compiler"
require_relative "contract"

module Giraffe
  module Workflows
    # Loads file-backed workflow templates (*.yml, *.yaml, *.json) from ordered workflow directories.
    class DirectoryLoader
      MAX_BYTES = 65_536
      EXTENSIONS = %w[.yml .yaml .json].freeze
      RESERVED_IDS = (Contract::RESERVED + [Compiler::DRAFT_PRESET] + Contract::PROJECT_PRESETS.keys).freeze

      def self.load(dirs) = new(dirs).load

      def initialize(dirs)
        @dirs = Array(dirs)
      end

      def load
        dirs.each_with_object({}) { |dir, templates| load_dir(dir, into: templates) }
      end

      private

      attr_reader :dirs

      def load_dir(dir, into:)
        raise Invalid, "Workflow directory cannot be a symlink: #{dir}" if File.symlink?(dir)
        return unless File.directory?(dir)
        seen = {}
        workflow_files(dir).each { |path| register(load_file(path), dir: dir, seen: seen, into: into) }
      end

      def register(form, dir:, seen:, into:)
        id = form["id"]
        raise Invalid, "Duplicate workflow ID #{id.inspect} in #{dir}." if seen.key?(id)
        seen[id] = true
        into[id] = form
      end

      def workflow_files(dir)
        Dir.children(dir).sort.filter_map { |name| candidate_path(dir: dir, name: name) }
      end

      def candidate_path(dir:, name:)
        return nil if name.start_with?(".") || !EXTENSIONS.include?(File.extname(name).downcase)
        path = File.join(dir, name)
        return nil if File.directory?(path) && !File.symlink?(path)
        path
      end

      def load_file(path)
        raise Invalid, "Workflow file cannot be a symlink: #{path}" if File.symlink?(path)
        raise Invalid, "Workflow file is not a regular file: #{path}" unless File.file?(path)
        raw = parse_text(read_bounded(path), path: path)
        normalize(raw, path: path)
      end

      def read_bounded(path)
        raise Invalid, "Workflow file exceeds 64 KB: #{path}" if File.size(path) > MAX_BYTES
        text = File.read(path, encoding: Encoding::UTF_8)
        raise Invalid, "Workflow file exceeds 64 KB: #{path}" if text.bytesize > MAX_BYTES
        text
      end

      def parse_text(text, path:)
        return parse_yaml(text, path: path) if path.downcase.end_with?(".yml", ".yaml")
        parse_json(text, path: path)
      end

      def parse_yaml(text, path:)
        parsed = YAML.safe_load(text, aliases: false)
        raise Invalid, "Invalid workflow YAML in #{path}: top-level mapping required." unless parsed.is_a?(Hash)
        stringify_keys(parsed)
      rescue Psych::Exception => error
        raise Invalid, "Invalid workflow YAML in #{path}: #{error.message}"
      end

      def parse_json(text, path:)
        parsed = JSON.parse(text)
        raise Invalid, "Invalid workflow JSON in #{path}: top-level mapping required." unless parsed.is_a?(Hash)
        parsed
      rescue JSON::ParserError => error
        raise Invalid, "Invalid workflow JSON in #{path}: #{error.message}"
      end

      def stringify_keys(value)
        return value.transform_keys(&:to_s).transform_values { |item| stringify_keys(item) } if value.is_a?(Hash)
        value.is_a?(Array) ? value.map { |item| stringify_keys(item) } : value
      end

      def normalize(raw, path:)
        stem = File.basename(path, File.extname(path))
        form = default_fields(stem).merge(raw)
        raise Invalid, "Reserved workflow ID #{form['id'].inspect} cannot be defined in #{path}." if RESERVED_IDS.include?(form["id"])
        form
      end

      def default_fields(stem)
        {"id" => stem, "version" => 1, "scope" => "repository", "parent" => "default", "nodes" => [], "settings" => {}}
      end
    end
  end
end
