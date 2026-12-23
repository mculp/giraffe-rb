# frozen_string_literal: true

require "open3"

module Giraffe
  module Eval
    # Runs the repository's own RuboCop, or Sandi's deterministic rules, on only the Ruby files changed since a commit,
    # committed or not, or git's whitespace check on every changed file. It exits 0 when there are none. Sandi's
    # guidelines are left out: they need a model, and record its answers in .sandi-judgments.json.
    #
    # Each trial gets a copy of this file, so it needs nothing beside it: bundle exec ruby changed_style.rb sandi BASE_SHA
    class ChangedStyle
      TOOLS = %w[rubocop sandi whitespace].freeze
      TRACKED = %w[git diff --name-only --diff-filter=d -z].freeze
      UNTRACKED = %w[git ls-files --others --exclude-standard -z].freeze

      def initialize(tool, base:)
        abort("usage: changed_style.rb #{TOOLS.join('|')} BASE_SHA") unless TOOLS.include?(tool) && base.to_s.match?(/\A\h{7,64}\z/)
        @tool, @base = tool, base
      end

      # The exit status.
      def call
        return whitespace if tool == "whitespace"
        return report("no changed Ruby files") if files.empty?
        tool == "sandi" ? sandi : rubocop
      end

      private

      attr_reader :tool, :base

      def files
        @files ||= (listed([*TRACKED, base]) | listed(UNTRACKED)).select { |path| path.end_with?(".rb") && File.file?(path) }
      end

      def listed(argv)
        out, status = Open3.capture2(*argv)
        status.success? ? out.split("\0") : abort("#{argv.first(2).join(' ')} failed")
      end

      # git diff leaves out files git does not track yet, so each is compared with nothing.
      def whitespace
        untracked = listed(UNTRACKED).map { |path| %W[git diff --no-index --check -- /dev/null #{path}] }
        found = [["git", "diff", "--check", base], *untracked].map { |argv| checked(argv) }.join
        puts found
        report(found.empty? ? "clean" : "errors found", failed: !found.empty?)
      end

      # What the check found. Git exits above 3 when it could not look at all.
      def checked(argv)
        out, status = Open3.capture2(*argv)
        status.exitstatus.to_i.between?(0, 3) && status.exited? ? out : abort("git diff --check failed")
      end

      def rubocop
        ran = system("rubocop", "--cache", "false", *files)
        ran.nil? ? 127 : Process.last_status.exitstatus.to_i
      end

      def sandi
        require "sandi"
        found = Sandi::Settings.new(".sandi.yml").rules.flat_map { |rule| rule.findings_in(sources) }
        found.each { |finding| puts "#{finding.file}: #{finding.problem}" }
        report("#{found.size} offenses in #{files.size} changed files", failed: found.any?)
      end

      def sources = @sources ||= Sandi::Places.new(files, root: Dir.pwd).sources

      def report(line, failed: false)
        puts "#{tool}: #{line}"
        failed ? 1 : 0
      end
    end
  end
end

exit Giraffe::Eval::ChangedStyle.new(ARGV[0], base: ARGV[1]).call if $PROGRAM_NAME == __FILE__
