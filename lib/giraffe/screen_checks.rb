# frozen_string_literal: true

require "digest"
require "fileutils"
require_relative "screen_checks/view_diff"

module Giraffe
  # Runs what a repository declares to look at its screens, in a checkout of its own, and keeps what they draw.
  # A browser suite needs the network, so these alone get it. They are still the candidate's code, so the rest of
  # the sandbox holds.
  class ScreenChecks
    def self.ui_diff?(paths, patterns: [], mode: "screen_checks")
      ViewDiff.new(patterns: patterns, mode: mode).any_path?(paths)
    end

    def self.view_path?(path, patterns: [])
      ViewDiff.new(patterns: patterns).view_file?(path)
    end

    def initialize(git:, checks:, worktree:, commands:)
      @git, @checks, @worktree, @commands = git, checks, worktree, commands
    end

    # What each command did, and the pictures they left, copied under `keep_in` by the names they gave them.
    def run(candidate, keep_in:)
      git.at_commit(worktree, sha: candidate) { |tree| run_in_checkout(tree: tree, keep_in: keep_in) }
    end

    # Whether any changed file between two commits touches UI/view code (reusing the core view-diff classifier).
    def ui_diff?(from:, to:, patterns: [], mode: "screen_checks")
      ViewDiff.new(patterns: patterns, mode: mode).any_changed?(git: git, worktree: worktree, from: from, to: to)
    end

    private

    attr_reader :git, :checks, :worktree, :commands

    def run_in_checkout(tree:, keep_in:)
      shots = File.join(File.dirname(tree), "shots")
      FileUtils.mkdir_p(shots)
      results = commands.map { |argv| run_one(tree: tree, argv: argv, shots: shots) }
      [results, keep(shots: shots, keep_in: keep_in)]
    end

    # Recorded as declared: the directory it was given is gone by the time anyone reads this.
    def run_one(tree:, argv:, shots:)
      expanded = [argv.map { |arg| arg.gsub("{shots}", shots) }]
      checks.run(tree, commands: expanded, network: true).first.merge("command" => argv)
    end

    # Regular files only: the candidate's code chose what is here, and a link could point anywhere.
    def keep(shots:, keep_in:)
      Dir.glob("**/*.png", base: shots).sort.filter_map do |name|
        source = File.join(shots, name)
        copy(source: source, target: File.join(keep_in, name), name: name) if File.lstat(source).file?
      end
    end

    def copy(source:, target:, name:)
      FileUtils.mkdir_p(File.dirname(target))
      FileUtils.cp(source, target)
      {"name" => name, "path" => target, "sha256" => Digest::SHA256.file(target).hexdigest, "bytes" => File.size(target)}
    end
  end
end
