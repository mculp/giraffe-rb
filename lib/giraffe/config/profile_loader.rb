# frozen_string_literal: true

require "digest"
require_relative "../errors"

module Giraffe
  class Config
    # Reads declared instruction and skill files relative to a configuration root,
    # keeping each file's bytes, digest, and size limit check in one place.
    class ProfileLoader
      MAX_BYTES = 65_536

      def self.load(data:, root:) = new(data: data, root: root).load

      def initialize(data:, root:)
        @data, @root = data, root
      end

      def load
        inputs.transform_values { |paths| load_group(paths) }
      end

      private

      attr_reader :data, :root

      def inputs
        skills = data.fetch("skills", {})
        raise Error, "skills must map role names to file path arrays" unless skills.is_a?(Hash)
        {"instructions" => data.fetch("instructions", [])}.merge(skills)
      end

      def load_group(paths)
        raise Error, "profile inputs must be file path arrays" unless paths.is_a?(Array) && paths.all? { |item| item.is_a?(String) && !item.strip.empty? }
        paths.map { |path| read_entry(path) }
      end

      def read_entry(path)
        full = File.expand_path(path, root)
        text = File.read(full, encoding: Encoding::UTF_8)
        raise Error, "profile input exceeds 64 KB: #{full}" if text.bytesize > MAX_BYTES
        {"path" => full, "sha256" => Digest::SHA256.hexdigest(text), "text" => text}
      end
    end
  end
end
