# frozen_string_literal: true

require_relative "../errors"
require_relative "validator"

module Giraffe
  class Config
    # Merges configuration layers from parent packs to child configs and rewrites pack-local paths.
    module ExtendsMerge
      ADDITIVE_ARRAYS = %w[instructions ignored_checks shell_writes shell_domains screen_check_paths workflow_models].freeze
      SHALLOW_HASHES = %w[models check_env workflow_checks workflow_tools].freeze

      module_function

      def merge(base:, override:)
        override.each_with_object(base.dup) { |(key, value), acc| acc[key] = combine(key: key, old_val: acc[key], new_val: value) }
      end

      def combine(key:, old_val:, new_val:)
        return merge_skills(old_val: old_val, new_val: new_val) if key == "skills"
        return (old_val + new_val).uniq if ADDITIVE_ARRAYS.include?(key) && old_val.is_a?(Array) && new_val.is_a?(Array)
        return old_val.merge(new_val) if SHALLOW_HASHES.include?(key) && old_val.is_a?(Hash) && new_val.is_a?(Hash)
        new_val
      end

      def merge_skills(old_val:, new_val:)
        return new_val unless old_val.is_a?(Hash) && new_val.is_a?(Hash)
        old_val.merge(new_val) { |_role, prev, fresh| prev.is_a?(Array) && fresh.is_a?(Array) ? (prev + fresh).uniq : fresh }
      end

      def resolve_pack_paths(layer, root:)
        copy = layer.dup
        copy["instructions"] = anchor_list(copy["instructions"], root: root) if copy["instructions"].is_a?(Array)
        copy["skills"] = rewrite_skills(copy["skills"], root: root) if copy["skills"].is_a?(Hash)
        copy["workflow_tools"] = rewrite_tools(copy["workflow_tools"], root: root) if copy["workflow_tools"].is_a?(Hash)
        copy
      end

      def rewrite_list(items, root:, skip_flags: false)
        items.map { |item| resolve_entry(item, root: root, skip_flags: skip_flags) }
      end

      def rewrite_skills(skills, root:)
        skills.transform_values { |list| list.is_a?(Array) ? anchor_list(list, root: root) : list }
      end

      # Profile paths belong to the declaring pack even when missing, so a same-named child file never captures them.
      def anchor_list(items, root:)
        items.map { |item| item.is_a?(String) && !item.empty? && !item.start_with?("/", "~") ? File.expand_path(item, root) : item }
      end

      def rewrite_tools(tools, root:)
        tools.transform_values { |tool| rewrite_tool(tool, root: root) }
      end

      def rewrite_tool(tool, root:)
        return tool unless tool.is_a?(Hash) && tool["argv"].is_a?(Array)
        tool.merge("argv" => rewrite_list(tool["argv"], root: root, skip_flags: true))
      end

      def resolve_entry(entry, root:, skip_flags: false)
        return entry unless entry.is_a?(String) && !entry.empty?
        return entry if entry.start_with?("/", "~") || (skip_flags && entry.start_with?("-"))
        expanded_root = File.expand_path(root)
        candidate = File.expand_path(entry, expanded_root)
        inside_root?(candidate: candidate, expanded_root: expanded_root) && File.file?(candidate) ? candidate : entry
      end

      def inside_root?(candidate:, expanded_root:)
        prefix = expanded_root.end_with?(File::SEPARATOR) ? expanded_root : "#{expanded_root}#{File::SEPARATOR}"
        candidate.start_with?(prefix)
      end
    end

    # Resolves local and cached pack `extends:` chains with cycle detection, depth cap, and workflow directory discovery.
    class ExtendsLoader
      Result = Data.define(:data, :root, :workflow_dirs)
      MAX_DEPTH = 8
      DIRECTORY_CONFIGS = %w[config.yml config.yaml config.json giraffe.json].freeze
      PACK_REF = /\A([A-Za-z0-9][A-Za-z0-9_.-]*)\/([A-Za-z0-9][A-Za-z0-9_.-]*)@([^\s\0]+)\z/

      def self.load(path, env: ENV, home: nil, validate_keys: true)
        new(env: env, home: home, validate_keys: validate_keys).load(path)
      end

      def initialize(env: ENV, home: nil, validate_keys: true)
        @env, @home, @validate_keys = env, home, validate_keys
      end

      def load(path)
        full = File.expand_path(path)
        merged, dirs = resolve_file(full, stack: [], depth: 0)
        Result.new(data: merged, root: File.dirname(full), workflow_dirs: dirs.uniq)
      end

      private

      attr_reader :env, :home, :validate_keys

      def resolve_file(path, stack:, depth:)
        raise Error, "extends depth exceeds maximum of #{MAX_DEPTH}" if depth > MAX_DEPTH
        real = check_cycle!(path, stack: stack)
        raw = parse_layer(path)
        merge_with_parents(raw, path: path, stack: stack + [real], depth: depth)
      end

      def check_cycle!(path, stack:)
        real = File.realpath(path)
        raise Error, "circular extends detected: #{real}" if stack.include?(real)
        real
      rescue Errno::ENOENT => error
        raise(stack.any? ? Error.new("extended config not found: #{path}") : error)
      end

      def parse_layer(path)
        raw = Config.parse(path)
        validate_layer_keys!(raw, path: path) if validate_keys
        raw
      end

      def validate_layer_keys!(raw, path:)
        unknown = raw.keys - (Validator.allowed_keys + ["extends"])
        raise Error, "unknown configuration key(s) in #{path}: #{unknown.join(', ')}" if unknown.any?
      end

      def merge_with_parents(raw, path:, stack:, depth:)
        root = File.dirname(path)
        acc, dirs = resolve_parents(extract_extends(raw), from: root, stack: stack, depth: depth)
        own = depth.positive? ? ExtendsMerge.resolve_pack_paths(raw.except("extends"), root: root) : raw.except("extends")
        collect_workflow_dir(root, dirs: dirs)
        [ExtendsMerge.merge(base: acc, override: own), dirs]
      end

      def resolve_parents(refs, from:, stack:, depth:)
        refs.each_with_object([{}, []]) do |ref, (acc, dirs)|
          parent_data, parent_dirs = resolve_file(resolve_ref(ref, from: from), stack: stack, depth: depth + 1)
          acc.replace(ExtendsMerge.merge(base: acc, override: parent_data))
          dirs.concat(parent_dirs)
        end
      end

      def collect_workflow_dir(root, dirs:)
        wf_dir = File.join(root, "workflows")
        dirs << wf_dir if File.directory?(wf_dir) || File.symlink?(wf_dir)
      end

      def extract_extends(raw)
        return [] unless raw.key?("extends")
        list = raw["extends"].is_a?(String) ? [raw["extends"]] : raw["extends"]
        valid = list.is_a?(Array) && list.all? { |item| item.is_a?(String) && !item.strip.empty? && !item.include?("\0") }
        raise Error, "extends must be a path, pack ref, or array of them" unless valid
        list
      end

      def resolve_ref(ref, from:)
        return resolve_pack_ref(ref) if pack_ref?(ref)
        candidate = File.expand_path(ref, from)
        return resolve_directory_config(candidate) if File.directory?(candidate)
        return candidate if File.file?(candidate)
        raise Error, "extended config not found: #{candidate}"
      end

      def pack_ref?(ref) = !ref.start_with?("/", "./", "../", "~/") && PACK_REF.match?(ref)

      def resolve_pack_ref(ref)
        owner, repo, version = PACK_REF.match(ref).captures
        raise Error, "invalid pack ref: #{ref}" unless safe_pack_version?(version)
        resolve_directory_config(find_pack_dir(owner: owner, repo: repo, version: version))
      end

      def safe_pack_version?(version) = version.split("/").none? { |seg| seg.empty? || seg == "." || seg == ".." }

      def find_pack_dir(owner:, repo:, version:)
        roots = pack_roots
        found = roots.lazy.flat_map { |root| pack_candidates(root, owner: owner, repo: repo, version: version) }.find { |dir| File.directory?(dir) }
        return found if found
        expected = File.join(roots.first, owner, repo, version)
        raise Error, "pack #{owner}/#{repo}@#{version} not found locally; expected directory at #{expected} (set GIRAFFE_PACK_PATH or install the pack locally)"
      end

      def pack_candidates(root, owner:, repo:, version:) = [File.join(root, owner, repo, version), File.join(root, owner, "#{repo}@#{version}")]

      def pack_roots
        configured = env["GIRAFFE_PACK_PATH"].to_s.split(File::PATH_SEPARATOR).reject(&:empty?)
        return configured.map { |dir| File.expand_path(dir) } if configured.any?
        [File.join(home || Dir.home, ".cache", "giraffe", "packs")]
      end

      def resolve_directory_config(dir)
        found = DIRECTORY_CONFIGS.map { |name| File.join(dir, name) }.find { |file| File.file?(file) }
        return found if found
        raise Error, "no configuration file found in #{dir} (expected one of #{DIRECTORY_CONFIGS.join(', ')})"
      end
    end
  end
end
