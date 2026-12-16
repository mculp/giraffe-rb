# frozen_string_literal: true

require "fileutils"
require "securerandom"
require_relative "contract"

module Giraffe
  module Workflows
    # A single file per repository. Readers open the last atomic rename.
    # The lock covers validation of every descendant as well as the write.
    class Store
      LIMIT = 4 * 1024 * 1024

      def initialize(config)
        key = Contract.digest([config["repo"], config["github_repo"]])
        @dir = File.join(config["runs_dir"], ".workflows")
        @path = File.join(@dir, "#{key}.json")
      end

      def read
        safe_directory!
        return {} unless File.exist?(path) || File.symlink?(path)
        data = File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) { |file| read_file(file) }
        parse(data)
      end

      def edit
        safe_directory!
        FileUtils.mkdir_p(dir, mode: 0o700)
        lock { yield(read).tap { |forms| write(forms) } }
      end

      private

      attr_reader :dir, :path

      def safe_directory!
        raise Invalid, "Unsafe workflow library directory." if File.symlink?(dir)
      end

      def read_file(file)
        raise Invalid, "Invalid workflow library." unless file.stat.file? && file.stat.size <= LIMIT
        data = file.read(LIMIT + 1)&.force_encoding(Encoding::UTF_8)
        raise Invalid, "Invalid workflow library." unless data&.valid_encoding?
        data
      end

      def parse(data)
        forms = JSON.parse(data)
        raise Invalid, "Invalid workflow library." unless forms.is_a?(Hash) && forms.none? { |k, v| !v.is_a?(Hash) || k != v["id"] || k == "default" }
        forms
      rescue JSON::ParserError, TypeError
        raise Invalid, "The workflow library could not be read."
      end

      def lock
        File.open("#{path}.lock", File::RDWR | File::CREAT | File::NOFOLLOW, 0o600) do |file|
          raise Invalid, "Invalid workflow lock." unless file.stat.file?
          file.flock(File::LOCK_EX)
          yield
        end
      end

      def write(forms)
        temporary = "#{path}.#{SecureRandom.hex(8)}"
        save(temporary: temporary, data: JSON.generate(forms))
        File.rename(temporary, path)
      ensure
        FileUtils.rm_f(temporary) if temporary
      end

      def save(temporary:, data:)
        raise Invalid, "The workflow library is full." if data.bytesize > LIMIT
        File.open(temporary, "wx", 0o600) { |f| f.write(data); f.flush; f.fsync }
      end
    end
  end
end
