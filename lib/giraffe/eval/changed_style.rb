# frozen_string_literal: true

require "open3"

module Giraffe
  module Eval
    # Runs the repository's own RuboCop, or Sandi's deterministic rules, on only the Ruby files changed since a commit,
    # committed or not. It exits 0 when there are none. Sandi's guidelines are left out: they need a model, and record
    # its answers in .sandi-judgments.json.
    #
    # Each trial gets a copy of this file, so it needs nothing beside it: bundle exec ruby changed_style.rb sandi BASE_SHA
    class ChangedStyle
      TOOLS = %w[rubocop sandi].freeze
      LISTS = [%w[git diff --name-only --diff-filter=d -z], %w[git ls-files --others --exclude-standard -z]].freeze

      def initialize(tool, base:)
        abort("usage: changed_style.rb #{TOOLS.join('|')} BASE_SHA") unless TOOLS.include?(tool) && base.to_s.match?(/\A\h{7,64}\z/)
        @tool, @base = tool, base
      end

      # The exit status.
      def call
        return report("no changed Ruby files") if files.empty?
        tool == "sandi" ? sandi : rubocop
      end

      private

      attr_reader :tool, :base

      def files
        @files ||= [[*LISTS.first, base], LISTS.last].flat_map { |argv| listed(argv) }.uniq.select { |path| path.end_with?(".rb") && File.file?(path) }
      end

      def listed(argv)
        out, status = Open3.capture2(*argv)
        status.success? ? out.split("\0") : abort("#{argv.first(2).join(' ')} failed")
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
