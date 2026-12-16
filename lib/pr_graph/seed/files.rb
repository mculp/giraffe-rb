# frozen_string_literal: true

require "fileutils"
require "tempfile"

module PrGraph
  module Seed
    class Files
      def initialize(script, manifest:)
        @script, @manifest = script, manifest
      end

      def locked
        lock = open_lock
        yield self
      ensure
        lock&.close
      end

      def read_script = File.binread(script)
      def write_script(content) = write(script, content: content)
      def write_manifest(content) = write(manifest, content: JSON.pretty_generate(content) + "\n")

      def read_manifest
        JSON.parse(File.binread(manifest)) if File.exist?(manifest)
      rescue JSON::ParserError => error
        raise SeedContract::SeedError, "existing seed manifest is invalid JSON: #{error.message}"
      end

      private

      attr_reader :script, :manifest

      def open_lock
        ensure_directory(manifest)
        claim(File.open("#{manifest}.lock", File::RDWR | File::CREAT, 0o600))
      rescue SystemCallError => error
        raise SeedContract::SeedError, "cannot lock seed manifest: #{error.message}"
      end

      def claim(lock)
        return lock if lock.flock(File::LOCK_EX | File::LOCK_NB)
        raise SeedContract::SeedError, "another seed process owns the mutation manifest"
      rescue StandardError
        lock.close
        raise
      end

      def ensure_directory(path)
        directory = File.dirname(File.expand_path(path))
        FileUtils.mkdir_p(directory)
        directory
      end

      def write(path, content:)
        directory = ensure_directory(path)
        Tempfile.create([".pr-graph-seed", ".tmp"], directory) { |file| replace(path, file: file, content: content) }
      end

      def replace(path, file:, content:)
        file.binmode
        file.write(content)
        file.flush
        file.fsync
        File.rename(file.path, path)
      end
    end
  end
end
