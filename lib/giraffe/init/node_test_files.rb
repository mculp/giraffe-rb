# frozen_string_literal: true

module Giraffe
  class Init
    # Finds Node test files by `node --test` naming rules and tells whether they need the Orca SDK.
    class NodeTestFiles
      SKIPPED_DIRS = %w[node_modules .git].freeze
      TEST_NAME = /\A(?:.+[._-]test|test|test-.+)\.(?:js|mjs|cjs)\z/
      TEST_DIRS = %w[test tests].freeze
      ORCA_IMPORT = %r{['"]orca(/[^'"]*)?['"]}

      def self.for(dir) = new(dir)

      def initialize(dir) = @dir = dir

      def any? = files.any?
      def orca_sdk? = files.any? { |file| ORCA_IMPORT.match?(read_text(file)) }
      def plain? = any? && !orca_sdk?

      private

      attr_reader :dir

      def files
        @files ||= Dir.glob(File.join(dir, "**", "*.{js,mjs,cjs}")).select { |file| test_file?(relative(file)) }.sort
      end

      def test_file?(rel)
        parts = rel.split("/")
        return false if parts.intersect?(SKIPPED_DIRS)
        TEST_NAME.match?(parts.last) || parts[0...-1].intersect?(TEST_DIRS)
      end

      def relative(file) = file.delete_prefix(File.join(dir, ""))

      def read_text(file)
        File.read(file, encoding: Encoding::UTF_8).scrub
      rescue SystemCallError
        ""
      end
    end
  end
end
