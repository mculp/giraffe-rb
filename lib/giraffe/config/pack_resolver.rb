# frozen_string_literal: true

require_relative "../errors"

module Giraffe
  class Config
    # Turns one `extends:` entry (a file, a pack directory, or an OWNER/REPO@REF pack) into a configuration file path.
    class PackResolver
      DIRECTORY_CONFIGS = %w[config.yml config.yaml config.json giraffe.json].freeze
      PACK_REF = /\A([A-Za-z0-9][A-Za-z0-9_.-]*)\/([A-Za-z0-9][A-Za-z0-9_.-]*)@([^\s\0]+)\z/

      Pack = Data.define(:owner, :repo, :version) do
        def self.parse(ref) = new(*PACK_REF.match(ref).captures)
        def safe? = version.split("/", -1).none? { |segment| ["", ".", ".."].include?(segment) }
        def directories(root) = [File.join(root, owner, repo, version), File.join(root, owner, "#{repo}@#{version}")]
        def to_s = "#{owner}/#{repo}@#{version}"
      end

      def initialize(env: ENV, home: nil)
        @env, @home = env, home
      end

      def resolve(ref, from:)
        return directory_config(pack_directory(Pack.parse(ref))) if pack_ref?(ref)
        candidate = File.expand_path(ref, from)
        return directory_config(candidate) if File.directory?(candidate)
        raise Error, "extended config not found: #{candidate}" unless File.file?(candidate)
        candidate
      end

      private

      attr_reader :env, :home

      def pack_ref?(ref) = PACK_REF.match?(ref)

      def pack_directory(pack)
        raise Error, "invalid pack ref: #{pack}" unless pack.safe?
        candidates = roots.flat_map { |root| pack.directories(root) }
        candidates.find { |dir| File.directory?(dir) } || missing_pack(pack, expected: candidates.first)
      end

      def missing_pack(pack, expected:)
        raise Error, "pack #{pack} not found locally; expected directory at #{expected} (set GIRAFFE_PACK_PATH or install the pack locally)"
      end

      def roots
        configured = env["GIRAFFE_PACK_PATH"].to_s.split(File::PATH_SEPARATOR).reject(&:empty?)
        return configured.map { |dir| File.expand_path(dir) } if configured.any?
        [File.join(home || Dir.home, ".cache", "giraffe", "packs")]
      end

      def directory_config(dir)
        found = DIRECTORY_CONFIGS.map { |name| File.join(dir, name) }.find { |file| File.file?(file) }
        found || raise(Error, "no configuration file found in #{dir} (expected one of #{DIRECTORY_CONFIGS.join(', ')})")
      end
    end
  end
end
