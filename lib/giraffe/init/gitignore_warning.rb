# frozen_string_literal: true

require "pathname"

module Giraffe
  class Init
    # Reports, without touching any file, when .gitignore would hide the generated .giraffe config.
    class GitignoreWarning
      GIRAFFE = ".giraffe"
      MESSAGE = "%<ignore>s hides %<config>s, so the config file will not be committed. " \
                "Narrow .gitignore to .giraffe/runs/ so the config can be committed."

      def self.call(dir:, config_path:) = new(dir: dir, config_path: config_path).call

      def initialize(dir:, config_path:)
        @dir = File.expand_path(dir)
        @config_path = File.expand_path(config_path)
      end

      def call
        return [] unless relative.start_with?("#{GIRAFFE}/")
        hit = sources.find { |path, prefix| hides?(path: path, prefix: prefix) }
        hit ? [format(MESSAGE, ignore: hit.first, config: relative)] : []
      end

      private

      attr_reader :dir, :config_path

      def relative = @relative ||= Pathname.new(config_path).relative_path_from(Pathname.new(dir)).to_s

      def sources
        list = [[File.join(dir, ".gitignore"), ""]]
        root, sub = git_location
        list << [File.join(root, ".gitignore"), "#{sub}/"] if root && sub && root != dir
        list.select { |path, _| File.file?(path) }
      end

      def git_location
        meta = Config::RepoDefaults.inspect_repo(dir)
        sub = meta["repo_subdir"].to_s
        [meta["git_root"], sub.empty? ? nil : sub]
      end

      def hides?(path:, prefix:)
        lines = File.readlines(path, chomp: true).map(&:strip).reject { |l| l.empty? || l.start_with?("#") }
        (lines & hiding(prefix)).any? && (lines & forms("#{prefix}#{relative}", mark: "!")).empty?
      end

      def hiding(prefix)
        base = ["#{prefix}#{GIRAFFE}", "#{prefix}#{GIRAFFE}/", "#{prefix}#{GIRAFFE}/*", "#{prefix}#{relative}"]
        extra = prefix.empty? ? ["**/#{GIRAFFE}", "**/#{GIRAFFE}/"] : [GIRAFFE, "#{GIRAFFE}/", "**/#{GIRAFFE}", "**/#{GIRAFFE}/"]
        base.flat_map { |p| forms(p) } + extra
      end

      def forms(pattern, mark: "") = [mark + pattern, "#{mark}/#{pattern}"]
    end
  end
end
