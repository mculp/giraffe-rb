# frozen_string_literal: true

require "json"
require "optparse"
require_relative "arms"
require_relative "claude_client"
require_relative "grader"
require_relative "markdown_report"
require_relative "opencode_client"
require_relative "scorecard"
require_relative "worktree"

module GiraffeAbBench
  # Parses CLI flags for the pinned-commit A/B bench runner.
  class Options
    DEFAULTS = {
      dry_run: false, axis: "all", tasks: nil, timeout: 180,
      build_model: "sonnet", review_model: "sonnet",
      research_cli: "claude", research_model: "haiku",
      tasks_path: File.expand_path("tasks.json", __dir__),
      output: nil, summary: nil, scorecard: nil
    }.freeze

    def self.parse(argv)
      opts = DEFAULTS.dup
      parser(opts).parse!(argv.dup)
      opts
    end

    def self.parser(opts)
      OptionParser.new do |spec|
        add_mode_flags(spec: spec, opts: opts)
        add_model_flags(spec: spec, opts: opts)
        add_output_flags(spec: spec, opts: opts)
      end
    end

    def self.add_mode_flags(spec:, opts:)
      spec.on("--dry-run", "Offline red-on-base / green-on-solution verification") { opts[:dry_run] = true }
      spec.on("--axis AXIS", %w[review research all], "Axis: review, research, or all") { |val| opts[:axis] = val }
      spec.on("--tasks IDS", "Comma-separated task IDs") { |val| opts[:tasks] = val.split(",") }
      spec.on("--timeout SEC", Integer, "Per-arm wall timeout in seconds") { |val| opts[:timeout] = val }
    end

    def self.add_model_flags(spec:, opts:)
      spec.on("--build-model MODEL", "Primary BUILD model") { |val| opts[:build_model] = val }
      spec.on("--review-model MODEL", "Adversarial review model") { |val| opts[:review_model] = val }
      spec.on("--research-cli CLI", %w[opencode claude], "Cheap research CLI") { |val| opts[:research_cli] = val }
      spec.on("--research-model MODEL", "Cheap research model") { |val| opts[:research_model] = val }
    end

    def self.add_output_flags(spec:, opts:)
      spec.on("--tasks-file PATH", "Path to tasks.json") { |val| opts[:tasks_path] = val }
      spec.on("--output PATH", "JSONL output path") { |val| opts[:output] = val }
      spec.on("--summary PATH", "JSON summary output path") { |val| opts[:summary] = val }
      spec.on("--scorecard PATH", "Markdown scorecard output path") { |val| opts[:scorecard] = val }
    end
  end

  # Verifies offline that every pinned task fails on base_sha and passes on solution_sha.
  class DryRunner
    def initialize(worktree:, grader:)
      @worktree, @grader = worktree, grader
    end

    def verify_all(tasks)
      tasks.map { |task| verify_task(task) }
    end

    def verify_task(task)
      base = grade_at(sha: task.fetch("base_sha"), task: task)
      sol = grade_at(sha: task.fetch("solution_sha"), task: task)
      {"task_id" => task.fetch("id"), "base_passed" => base.passed, "base_failures" => base.failures,
       "solution_passed" => sol.passed, "solution_tests" => sol.tests_run,
       "verified" => !base.passed && sol.passed}
    end

    private

    attr_reader :worktree, :grader

    def grade_at(sha:, task:)
      worktree.with_checkout(sha: sha, prefix: "ab-dry-") { |dir| grader.grade(worktree: dir, task: task) }
    end
  end

  # Executes live (task, arm) trials, reusing the shared baseline across review and research axes.
  class BenchRunner
    def initialize(repo_root:, options:, io: $stdout)
      @repo_root, @options, @io = repo_root, options, io
      @worktree = Worktree.new(repo_root: repo_root)
      @grader = Grader.new(worktree_manager: worktree)
    end

    def run
      tasks = load_tasks
      return run_dry(tasks) if options[:dry_run]
      run_live(tasks)
    end

    def load_tasks
      all = JSON.parse(File.read(options.fetch(:tasks_path)))
      filter = options[:tasks]
      filter ? all.select { |task| filter.include?(task["id"]) } : all
    end

    private

    attr_reader :repo_root, :options, :io, :worktree, :grader

    def run_dry(tasks)
      checks = DryRunner.new(worktree: worktree, grader: grader).verify_all(tasks)
      io.puts(JSON.pretty_generate(checks))
      checks.all? { |row| row["verified"] } ? 0 : 1
    end

    def run_live(tasks)
      rows = execute_axes(tasks)
      report = Scorecard.new(tasks: tasks, rows: rows).summary
      write_outputs(rows: rows, report: report, tasks: tasks)
      0
    end

    def execute_axes(tasks)
      cache = {}
      selected_arms.flat_map { |arm| tasks.map { |task| run_or_reuse(task: task, arm: arm, cache: cache) } }
    end

    def selected_arms
      case options[:axis]
      when "review" then %w[self_introspection adversarial_review]
      when "research" then %w[inline_research cheap_research]
      else %w[self_introspection adversarial_review inline_research cheap_research]
      end
    end

    def run_or_reuse(task:, arm:, cache:)
      key = [task.fetch("id"), canonical_arm(arm)]
      base_row = cache[key] ||= run_trial(task: task, arm: arm)
      row = base_row.merge("arm" => arm, "axis" => axis_for(arm))
      append_jsonl(row)
      row
    end

    def canonical_arm(arm) = %w[self_introspection inline_research].include?(arm) ? "baseline_inline_self" : arm
    def axis_for(arm) = %w[self_introspection adversarial_review].include?(arm) ? "review" : "research"

    def run_trial(task:, arm:)
      started = monotonic
      io.puts("[ab_bench] start task=#{task['id']} arm=#{arm}")
      io.flush
      execute_in_worktree(task: task, arm: arm, started: started)
    end

    def execute_in_worktree(task:, arm:, started:)
      worktree.with_checkout(sha: task.fetch("base_sha"), prefix: "ab-live-") do |dir|
        telemetry = build_arm(arm).execute(task: task, worktree: dir)
        extras = [grader.grade(worktree: dir, task: task), worktree.diff_lines(worktree: dir), monotonic - started]
        finish_row(task: task, arm: arm, telemetry: telemetry, extras: extras)
      end
    end

    def finish_row(task:, arm:, telemetry:, extras:)
      grade, diff_lines, wall = extras
      meta = {"task_id" => task["id"], "subsystem" => task["subsystem"], "arm" => arm, "axis" => axis_for(arm)}
      row = telemetry.build_row(meta: meta, grade: grade, diff_lines: diff_lines, wall_seconds: wall)
      log_progress("done task=#{task['id']} arm=#{arm} passed=#{row['passed']} wall=#{row['wall_seconds']}s cost=$#{row['estimated_cost_usd']}")
      row
    end

    def log_progress(message)
      io.puts("[ab_bench] #{message}")
      io.flush
    end

    def build_arm(arm)
      return SelfIntrospectionArm.new(build_client: build_client, timeout: options[:timeout]) if canonical_arm(arm) == "baseline_inline_self"
      return CheapResearchArm.new(research_client: research_client, build_client: build_client, timeout: options[:timeout]) if arm == "cheap_research"
      AdversarialReviewArm.new(build_client: build_client, review_client: review_client, worktree_manager: worktree, timeout: options[:timeout])
    end

    def build_client = ClaudeClient.new(model: options[:build_model])
    def review_client = ClaudeClient.new(model: options[:review_model])

    def research_client
      return ClaudeClient.new(model: options[:research_model]) if options[:research_cli] == "claude"
      OpencodeClient.new(model: options[:research_model])
    end

    def append_jsonl(row)
      return unless options[:output]
      File.open(options[:output], "a") { |file| file.puts(JSON.generate(row)) }
    end

    def write_outputs(rows:, report:, tasks:)
      File.write(options[:summary], "#{JSON.pretty_generate(report)}\n") if options[:summary]
      return unless options[:scorecard]
      File.write(options[:scorecard], MarkdownReport.new(summary: report, tasks: tasks).render)
    end

    def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  # Single-constant Rule-4 entrypoint wrapper.
  class Cli
    def self.run(argv, repo_root: File.expand_path("../..", __dir__), io: $stdout)
      opts = Options.parse(argv)
      BenchRunner.new(repo_root: repo_root, options: opts, io: io).run
    end
  end
end
