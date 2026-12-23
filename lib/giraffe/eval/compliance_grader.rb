# frozen_string_literal: true

require "json"
require "rbconfig"
require_relative "../checks"
require_relative "grader"
require_relative "scope_inspector"
require_relative "verdict"

module Giraffe
  module Eval
    # Runs deterministic post-run compliance checks identically on Giraffe and Vanilla candidate trees inside the sandbox.
    class ComplianceGrader
      EVAL_ROOT = File.expand_path("../../..", __dir__)
      STEP_KEYS = %w[reproduce_before_fix ran_tests_after_final_edit ran_lint_or_style
                     rubocop_clean sandi_clean base_tests_clean scope_clean].freeze
      RUBOCOP_SCRIPT = <<~RUBY
        require "json"
        require "open3"
        config, *files = ARGV
        out, _err, status = Open3.capture3("rubocop", "--config", config, "--format", "json", "--cache", "false", *files)
        data = JSON.parse(out)
        count = data.dig("summary", "offense_count").to_i
        puts JSON.generate({"offenses" => count, "exit" => status.exitstatus})
      RUBY
      SANDI_SCRIPT = <<~RUBY
        require "json"
        require "sandi"
        settings_path, *files = ARGV
        rules = Sandi::Settings.new(settings_path).rules
        places = Sandi::Places.new(files, root: Dir.pwd)
        found = rules.flat_map { |rule| rule.findings_in(places.sources) }
        puts JSON.generate({"offenses" => found.size, "rules" => found.map(&:rule).uniq.sort})
      RUBY

      def self.style_checks(sandbox)
        env = Grader::NO_GIT_SETTINGS.merge("BUNDLE_GEMFILE" => File.join(EVAL_ROOT, "Gemfile"))
        Checks.new({"sandbox_checks" => sandbox, "check_timeout" => Grader::TIMEOUT, "check_env" => env})
      end

      def initialize(sandbox: true, checks: Grader.checks(sandbox), style_checks: ComplianceGrader.style_checks(sandbox))
        @checks, @style_checks = checks, style_checks
      end

      # Call BEFORE overlaying held-out solution_sha tests so base_tests, rubocop, and sandi see the exact candidate tree.
      def evaluate(directory, task:, trace:)
        scope = ScopeInspector.new(directory, base_sha: task.base_sha).inspect_changes
        base_ok = base_tests_clean?(directory, task: task, new_tests: scope[:new_test_files])
        rubocop = run_rubocop(directory, files: scope[:changed_rb_files])
        sandi = run_sandi(directory, files: scope[:changed_rb_files])
        build_report(trace: trace, scope: scope, results: {base_ok: base_ok, rubocop: rubocop, sandi: sandi})
      end

      # Combines compliance results with the held-out test outcome into final row fields.
      def self.finalize(compliance, held_out_passed:)
        compliant = held_out_passed && compliance[:base_tests_clean] && compliance[:rubocop_clean] &&
                    compliance[:sandi_clean] && compliance[:ran_tests_after_final_edit] && compliance[:scope_clean]
        compliance.merge(passed: held_out_passed, held_out_tests_passed: held_out_passed, cleanly_compliant: compliant)
      end

      private

      attr_reader :checks, :style_checks

      def build_report(trace:, scope:, results:)
        flags = trace_flags(trace).merge(style_flags(results), scope_flags(scope))
        skipped = skipped_steps(flags)
        flags.merge(skipped_steps: skipped, skipped_steps_count: skipped.size)
      end

      def trace_flags(trace)
        {reproduced_before_fix: !!trace[:reproduced_before_fix],
         ran_tests_after_final_edit: !!trace[:ran_tests_after_final_edit],
         ran_lint_or_style: !!trace[:ran_lint_or_style]}
      end

      def style_flags(results)
        {rubocop_clean: results[:rubocop][:clean], rubocop_offenses: results[:rubocop][:offenses],
         sandi_clean: results[:sandi][:clean], sandi_offenses: results[:sandi][:offenses],
         base_tests_clean: results[:base_ok]}
      end

      def scope_flags(scope)
        {scope_clean: scope[:scope_clean], changed_files_count: scope[:changed_files_count],
         unexpected_files: scope[:unexpected_files]}
      end

      def skipped_steps(flags)
        pairs = step_statuses(flags)
        STEP_KEYS.reject { |key| pairs[key] }
      end

      def step_statuses(flags)
        {"reproduce_before_fix" => flags[:reproduced_before_fix], "ran_tests_after_final_edit" => flags[:ran_tests_after_final_edit],
         "ran_lint_or_style" => flags[:ran_lint_or_style], "rubocop_clean" => flags[:rubocop_clean],
         "sandi_clean" => flags[:sandi_clean], "base_tests_clean" => flags[:base_tests_clean], "scope_clean" => flags[:scope_clean]}
      end

      def base_tests_clean?(directory, task:, new_tests:)
        paths = (task.grade_tests.select { |p| File.file?(File.join(directory, p)) } + new_tests).uniq
        return true if paths.empty?
        commands = paths.map { |path| task.test_argv(path, ruby: RbConfig.ruby) }
        Verdict.of(checks.run(directory, commands: commands)) == "passed"
      end

      def run_rubocop(directory, files:)
        return {clean: true, offenses: 0} if files.empty?
        argv = ["bundle", "exec", "ruby", "-e", RUBOCOP_SCRIPT, File.join(EVAL_ROOT, ".rubocop.yml"), *files]
        parse_offenses(style_checks.run(directory, commands: [argv]).first)
      end

      def run_sandi(directory, files:)
        return {clean: true, offenses: 0} if files.empty?
        argv = ["bundle", "exec", "ruby", "-e", SANDI_SCRIPT, File.join(EVAL_ROOT, ".sandi.yml"), *files]
        parse_offenses(style_checks.run(directory, commands: [argv]).first)
      end

      def parse_offenses(row)
        return {clean: false, offenses: -1} unless row && row["exit_code"].to_i.zero?
        count = JSON.parse(row["excerpt"].to_s.strip.lines.last.to_s).fetch("offenses").to_i
        {clean: count.zero?, offenses: count}
      rescue JSON::ParserError, KeyError
        {clean: false, offenses: -1}
      end
    end
  end
end
