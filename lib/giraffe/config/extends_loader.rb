# frozen_string_literal: true

require_relative "../errors"
require_relative "extends_merge"
require_relative "file_parser"
require_relative "pack_paths"
require_relative "pack_resolver"
require_relative "validator"

module Giraffe
  class Config
    # Loads a configuration file with its `extends:` chain, base layers first, and the workflow directories beside each.
    class ExtendsLoader
      Result = Data.define(:data, :root, :workflow_dirs)
      MAX_DEPTH = 8

      def self.load(path, validate_keys: true, resolver: PackResolver.new)
        new(validate_keys: validate_keys, resolver: resolver).load(path)
      end

      def initialize(validate_keys: true, resolver: PackResolver.new)
        @validate_keys, @resolver = validate_keys, resolver
      end

      def load(path)
        full = File.expand_path(path)
        data, dirs = resolve_file(full, stack: [])
        # Later directories override earlier ones, so a repeated directory keeps its last place.
        Result.new(data: data, root: File.dirname(full), workflow_dirs: dirs.reverse.uniq.reverse)
      end

      private

      attr_reader :validate_keys, :resolver

      def resolve_file(path, stack:)
        raise Error, "extends depth exceeds maximum of #{MAX_DEPTH}" if stack.size > MAX_DEPTH
        real = File.realpath(path)
        raise Error, "circular extends detected: #{real}" if stack.include?(real)
        merge_with_parents(parse_layer(path), path: path, stack: stack + [real])
      end

      def parse_layer(path)
        raw = FileParser.parse(path)
        validate_layer_keys!(raw, path: path) if validate_keys
        raw
      end

      def validate_layer_keys!(raw, path:)
        unknown = raw.keys - Validator.allowed_keys - ["extends"]
        raise Error, "unknown configuration key(s) in #{path}: #{unknown.join(', ')}" if unknown.any?
      end

      def merge_with_parents(raw, path:, stack:)
        root = File.dirname(path)
        base, dirs = resolve_parents(parent_refs(raw), from: root, stack: stack)
        own = raw.except("extends")
        own = PackPaths.anchor(own, root: root) if stack.size > 1
        [ExtendsMerge.merge(base: base, override: own), dirs + workflow_dir(root)]
      end

      def resolve_parents(refs, from:, stack:)
        refs.reduce([{}, []]) do |(data, dirs), ref|
          parent, parent_dirs = resolve_file(resolver.resolve(ref, from: from), stack: stack)
          [ExtendsMerge.merge(base: data, override: parent), dirs + parent_dirs]
        end
      end

      # A symlinked directory is reported so that loading its workflows can refuse it.
      def workflow_dir(root) = [File.join(root, "workflows")].select { |dir| File.directory?(dir) || File.symlink?(dir) }

      def parent_refs(raw)
        refs = raw.fetch("extends", [])
        refs = [refs] if refs.is_a?(String)
        valid = refs.is_a?(Array) && refs.all? { |ref| ref.is_a?(String) && !ref.strip.empty? && !ref.include?("\0") }
        raise Error, "extends must be a path, pack ref, or array of them" unless valid
        refs
      end
    end
  end
end
