# frozen_string_literal: true

module Giraffe
  class Init
    # Finds Node test files using the default patterns of `node --test`.
    class NodeTestFiles
      EXT = "(?:js|mjs|cjs)"
      NAME = /(?:\.test|-test|_test)\.#{EXT}\z|\Atest\.#{EXT}\z|\Atest-.*\.#{EXT}\z/
      SDK = %r{(?:from|import)\s*['"]orca(?:/[^'"]*)?['"]|(?:import|require)\(\s*['"]orca(?:/[^'"]*)?['"]\s*\)}
      SKIPPED = %w[node_modules .git].freeze

      def initialize(dir) = @dir = dir

      def files = @files ||= scripts.select { |rel| test_file?(rel) }
      def any? = files.any?
      def orca_sdk? = files.any? { |rel| imports_sdk?(rel) }
      def plain? = any? && !orca_sdk?
      def module_files? = candidates("mjs").any?

      private

      attr_reader :dir

      def scripts = candidates("{js,mjs,cjs}")

      def candidates(ext)
        Dir.glob("**/*.#{ext}", base: dir).reject { |rel| skipped?(rel) }.sort
      end

      def skipped?(rel) = rel.split("/").intersect?(SKIPPED)

      def test_file?(rel)
        parts = rel.split("/")
        parts.first(parts.size - 1).include?("test") || NAME.match?(parts.last)
      end

      def imports_sdk?(rel)
        SDK.match?(File.read(File.join(dir, rel), encoding: Encoding::UTF_8))
      rescue SystemCallError, ArgumentError
        false
      end
    end
  end
end
