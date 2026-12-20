# frozen_string_literal: true

module Giraffe
  class Init
    # Finds Node test files using the default patterns of `node --test`.
    class NodeTestFiles
      EXT = "(?:js|mjs|cjs|ts|mts|cts)"
      NAME = /(?:\.test|-test|_test)\.#{EXT}\z|\Atest\.#{EXT}\z|\Atest-.*\.#{EXT}\z/
      SDK = %r{(?:from|import)\s*['"]orca(?:/[^'"]*)?['"]|(?:import|require)\(\s*['"]orca(?:/[^'"]*)?['"]\s*\)}
      LOCAL = %r{(?:from|import)\s*['"](\.{1,2}/[^'"]*)['"]|(?:import|require)\(\s*['"](\.{1,2}/[^'"]*)['"]\s*\)}
      EXTENSIONS = %w[js mjs cjs ts mts cts].freeze
      STRINGS = %r{('(?:\\.|[^'\\\n])*'|"(?:\\.|[^"\\\n])*"|`(?:\\.|[^`\\])*`)|/\*.*?\*/|(?<![:\w])//[^\n]*}m
      TYPE_CLAUSE = /(?:\{[^}]*\}|\*(?:\s+as\s+[$\w]+)?|(?!from\b)[$\w]+(?:\s*,\s*(?:\{[^}]*\}|\*\s+as\s+[$\w]+))?)/
      TYPE_ONLY = /\b(?:import|export)\s+type\s+#{TYPE_CLAUSE}\s+from\s*['"][^'"]*['"]/
      SKIPPED = %w[node_modules .git].freeze

      def initialize(dir) = @dir = dir

      def files = @files ||= scripts.select { |rel| test_file?(rel) }
      def any? = files.any?
      def orca_sdk? = reachable.any? { |rel| imports_sdk?(rel) }
      def plain? = any? && !orca_sdk?
      def module_files? = candidates("mjs").any?

      private

      attr_reader :dir

      def scripts = candidates("{#{EXTENSIONS.join(",")}}")

      def candidates(ext)
        Dir.glob("**/*.#{ext}", base: dir).reject { |rel| skipped?(rel) }.sort
      end

      def skipped?(rel) = rel.split("/").intersect?(SKIPPED)

      def test_file?(rel)
        parts = rel.split("/")
        parts.first(parts.size - 1).include?("test") || NAME.match?(parts.last)
      end

      def imports_sdk?(rel) = SDK.match?(source(rel))

      def source(rel)
        File.read(File.join(dir, rel), encoding: Encoding::UTF_8).scrub.gsub(STRINGS) { Regexp.last_match(1) || "" }.gsub(TYPE_ONLY, "")
      rescue SystemCallError, ArgumentError
        ""
      end

      # Test files plus every local module they load, directly or transitively.
      def reachable = expand(files).uniq

      def expand(found)
        more = found.flat_map { |rel| local_imports(rel) } - found
        more.empty? ? found : expand(found + more.uniq)
      end

      def local_imports(rel)
        from = File.join(dir, File.dirname(rel))
        source(rel).scan(LOCAL).flatten.compact.filter_map { |spec| resolve(spec, from: from) }
      end

      def script?(file)
        ext = File.extname(file).delete(".")
        File.file?(file) && (ext.empty? || EXTENSIONS.include?(ext))
      end

      def resolve(spec, from:)
        path = File.expand_path(spec, from)
        base = File.expand_path(dir)
        return unless path.start_with?("#{base}/")
        found = [path, *EXTENSIONS.map { |ext| "#{path}.#{ext}" }].find { |file| script?(file) }
        found&.delete_prefix("#{base}/")
      end
    end
  end
end
