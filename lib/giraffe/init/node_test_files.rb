# frozen_string_literal: true

require_relative "node_detector"

module Giraffe
  class Init
    # Finds Node test files recursively and tells plain node:test files from Orca SDK-backed ones.
    class NodeTestFiles
      EXTRA_GLOBS = %w[**/*.test.{js,mjs,cjs} **/*-test.{js,mjs,cjs} **/*_test.{js,mjs,cjs}
        **/test-*.{js,mjs,cjs} **/test.{js,mjs,cjs} **/test/**/*.{js,mjs,cjs}].freeze
      SKIPPED = %w[node_modules .git].freeze
      SDK_IMPORT = %r{(?:\bfrom\s*|\bimport\s*\(?\s*)['"]orca(?:/[^'"]*)?['"]}

      def initialize(dir) = @dir = dir

      def present? = files.any?

      def sdk_backed? = files.any? { |file| SDK_IMPORT.match?(read(file)) }

      def plain? = present? && !sdk_backed?

      private

      attr_reader :dir

      def files
        @files ||= patterns.flat_map { |pat| Dir.glob(File.join(dir, pat)) }.uniq.select { |f| countable?(f) }
      end

      def patterns
        NodeDetector::NODE_TEST_GLOBS.flat_map { |pat| [pat, "**/#{pat}"] } + EXTRA_GLOBS
      end

      def countable?(file)
        File.file?(file) && (file.delete_prefix(dir).split(File::SEPARATOR) & SKIPPED).empty?
      end

      def read(file)
        File.read(file, encoding: Encoding::UTF_8)
      rescue SystemCallError
        ""
      end
    end
  end
end
