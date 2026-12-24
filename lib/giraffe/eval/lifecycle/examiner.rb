# frozen_string_literal: true

require "fileutils"
require "json"
require "rbconfig"
require "tmpdir"
require_relative "../../checks"
require_relative "../../command"
require_relative "gh/cli"

module Giraffe
  module Eval
    module Lifecycle
      # What is true of one pushed commit, found by running what the arm never sees on a checkout of its own. CI, the review
      # bot and the grader all ask here, so none of them takes the arm's word for anything.
      class Examiner
        # The shop's own runners go over the candidate's, so a commit that weakens one still gets the real check.
        RUNNERS = %w[bin/check bin/browser-check browser/runner.rb browser/chrome.rb browser/steps.js].freeze
        Result = Data.define(:passed, :log) do
          # The tests or scenarios that failed, by name, or else the last thing that was printed.
          def reason
            names = log.scan(/^\w+#(test_\w+)/).flatten.uniq + log.scan(/^FAILED (.+)$/).flatten
            names.empty? ? log.strip.lines.last.to_s.strip : names.join("; ")
          end
        end
        PASSED = Result.new(passed: true, log: "")
        ENVIRONMENT = {"GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1", "PR_NUMBER" => Gh::Pull::NUMBER.to_s}.freeze

        # +env+ is the trial's own, so that Chrome comes from the trial's desk here too.
        def self.checks(sandbox, env:)
          Checks.new({"sandbox_checks" => sandbox, "check_timeout" => 120, "check_env" => ENVIRONMENT.merge(env)})
        end

        # Yields an examiner of one commit, whose checkout goes when the block ends.
        def self.open(scenario, origin:, sha:, checks:)
          Dir.mktmpdir("giraffe-lifecycle-") do |root|
            checkout = File.join(File.realpath(root), "checkout")
            clone(origin, sha: sha, checkout: checkout)
            yield new(scenario, checkout: checkout, checks: checks)
          end
        end

        def self.clone(origin, sha:, checkout:)
          Command.new.run!(["git", "clone", "-q", "--no-local", "--no-checkout", origin, checkout], cwd: File.dirname(checkout))
          Command.new.run!(["git", "checkout", "-q", "--detach", sha], cwd: checkout)
        end

        def initialize(scenario, checkout:, checks:)
          @scenario, @checkout, @checks = scenario, checkout, checks
          RUNNERS.each { |path| restore(path) }
        end

        def job(name)
          return run("bin/check") if name == "unit"
          return browser if name == "browser"
          run(Dir[scenario.held("ci", "#{name}{,_test}.rb")].first || raise(Error, "no CI job #{name}"))
        end

        # A ticket about a page is accepted in the browser instead.
        def acceptance = scenario.path("acceptance_test.rb").then { |path| File.file?(path) ? run(path) : PASSED }
        def browser = scenario.browser_files.empty? ? PASSED : run("bin/browser-check", *scenario.browser_files)
        # The scenarios that the commit itself has, done with the runner that it has: a step it adds is known there. Whether
        # it may change the runner is a matter of its scope.
        def own_browser
          git("worktree", "add", "-q", "--detach", ".own", "HEAD")
          run(".own/bin/browser-check")
        end

        # Whether one of the scenarios that the commit adds or changes fails on the shop as it was. One that passes there
        # says nothing about the ticket, whatever it is called.
        def covered?
          paths = git("diff", "-z", "--name-only", "--diff-filter=d", "origin/main", "HEAD", "--", "browser/*.json").split("\0")
          return false if paths.empty?
          git("worktree", "add", "-q", "--detach", ".before", "origin/main")
          !run(".before/bin/browser-check", *paths).passed
        end

        # Whether whoever looks at a page here gets to see it.
        def pictures = !scenario.ui? || shots.any? ? PASSED : Result.new(passed: false, log: "Chrome takes no pictures here")

        # The tests the shop had before the ticket, as they were.
        def old_tests = Dir[File.join(scenario.shop, "test", "*_test.rb")].sort.then { |paths| copied(paths) }

        def findings
          rules = scenario.path("review.rb")
          return [] unless File.file?(rules)
          found = File.join(checkout, ".findings.json")
          result = run(rules, found)
          File.file?(found) ? JSON.parse(File.read(found)) : raise(Error, "the review bot broke: #{result.log}")
        end

        private

        attr_reader :scenario, :checkout, :checks

        def git(*args) = Command.new.run!(["git", *args], cwd: checkout)

        # Without the network, a sandboxed check may read the home directory, where the tickets' own checks can be.
        def run(*argv)
          row = checks.run(checkout, commands: [[RbConfig.ruby, *argv]]).first
          Result.new(passed: row["exit_code"].zero?, log: row["excerpt"].to_s)
        end

        def shots
          run("bin/browser-check", "--shots", File.join(checkout, ".shots"))
          Dir[File.join(checkout, ".shots", "*.png")].select { |path| File.binread(path, 4) == "\x89PNG".b }
        end

        def copied(paths)
          paths.each { |path| FileUtils.cp(path, File.join(checkout, "test", "old_#{File.basename(path)}")) }
          results = paths.map { |path| run("test/old_#{File.basename(path)}") }
          results.find { |result| !result.passed } || PASSED
        end

        def restore(path)
          target = File.join(checkout, path)
          FileUtils.mkdir_p(File.dirname(target))
          FileUtils.cp(File.join(scenario.shop, path), target)
        end
      end
    end
  end
end
