# frozen_string_literal: true

module GiraffeAbBench
  # Renders an empirical Markdown scorecard from aggregated summary data.
  class MarkdownReport
    def initialize(summary:, tasks:, dry_run: [])
      @summary, @tasks, @dry_run = summary, tasks, dry_run
    end

    def render
      [header, task_table, axis_section(title: "Axis A — Review Topology", axis_key: "review"),
       axis_section(title: "Axis B — Research Model Tier", axis_key: "research"), per_task_section].join("\n\n") + "\n"
    end

    private

    attr_reader :summary, :tasks, :dry_run

    def header = "# Giraffe Wave 4 Pinned-Commit A/B Eval Scorecard"

    def task_table
      lines = ["## 1. Pinned Tasks & Offline Red/Green Verification", "",
               "| Task ID | Subsystem | `base_sha` | `solution_sha` | Grade Tests | Offline Check |",
               "| --- | --- | --- | --- | --- | --- |"]
      tasks.each { |task| lines << task_row(task) }
      lines.join("\n")
    end

    def task_row(task)
      check = dry_run_status(task.fetch("id"))
      tests = task.fetch("grade_tests").join(", ")
      "| `#{task['id']}` | #{task['subsystem']} | `#{task['base_sha'][0, 8]}` | `#{task['solution_sha'][0, 8]}` | `#{tests}` | #{check} |"
    end

    def dry_run_status(id)
      row = dry_run.find { |item| item["task_id"] == id }
      return "not run" unless row
      row["verified"] ? "RED on base / GREEN on solution" : "CHECK FAILED"
    end

    def axis_section(title:, axis_key:)
      arms = summary.dig("axes", axis_key) || {}
      rows = arms.map { |arm, stats| arm_row(arm: arm, stats: stats) }
      (["## #{title}", "", AXIS_HEADER, AXIS_RULE] + rows).join("\n")
    end

    AXIS_HEADER = "| Arm | Pass Rate | Avg Wall (s) | Total Wall (s) | Calls | Input Tok | Output Tok | Est. Cost ($) | Models |"
    AXIS_RULE = "| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |"

    def arm_row(arm:, stats:)
      rate = "#{stats['passed']}/#{stats['runs']}"
      models = Array(stats["model_ids"]).join(", ")
      "| `#{arm}` | #{rate} | #{stats['avg_wall_seconds']} | #{stats['total_wall_seconds']} | " \
        "#{stats['model_calls']} | #{stats['input_tokens']} | #{stats['output_tokens']} | " \
        "#{format('%.4f', stats['estimated_cost_usd'])} | `#{models}` |"
    end

    def per_task_section
      lines = ["## Per-Task Trial Results", "",
               "| Task | Arm | Passed | Tests | Wall (s) | Calls | In Tok | Out Tok | Cost ($) | Diff | Error |",
               "| --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |"]
      Array(summary["runs"]).each { |row| lines << run_row(row) }
      lines.join("\n")
    end

    def run_row(row)
      status = row["passed"] ? "PASS" : "FAIL"
      err = row["error"].nil? ? "-" : row["error"]
      "| `#{row['task_id']}` | `#{row['arm']}` | #{status} | #{row['tests_run']} (#{row['failures']} fail) | " \
        "#{row['wall_seconds']} | #{row['model_calls']} | #{row['input_tokens']} | #{row['output_tokens']} | " \
        "#{format('%.4f', row['estimated_cost_usd'])} | #{row['diff_lines']} | #{err} |"
    end
  end
end
