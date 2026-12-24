# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/doctor_fixture"

module DoctorAdvisoryHelpers
  include DoctorFixture

  private

  def advisories(overrides = {}, **options)
    report = doctor(path: write_valid_config(overrides), **options)
    assert report["ok"], report.inspect
    report["checks"].select { |row| %w[orca_runs_dir sandbox_commands hooks_path].include?(row["id"]) }
  end

  def ids(rows) = rows.map { |row| row["id"] }
end

class DoctorRunsDirAdvisoryTest < Minitest::Test
  include DoctorAdvisoryHelpers

  def test_orca_plugin_with_in_tree_runs_dir_warns_without_blocking
    File.write(File.join(repo, "orca-plugin.json"), "{}")
    rows = advisories({"runs_dir" => "../.giraffe/runs"})
    assert_equal [["orca_runs_dir", "warn"]], rows.map { |row| row.values_at("id", "status") }
  end

  def test_orca_plugin_with_out_of_tree_runs_dir_is_clean
    File.write(File.join(repo, "orca-plugin.json"), "{}")
    assert_empty advisories({"runs_dir" => "../../.giraffe-runs/repo"})
  end

  def test_runs_dir_inside_a_nested_plugin_warns
    plugin = File.join(repo, "plugins", "demo").tap { |dir| FileUtils.mkdir_p(dir) }
    File.write(File.join(plugin, "orca-plugin.json"), "{}")
    assert_equal ["orca_runs_dir"], ids(advisories({"runs_dir" => "../plugins/demo/.runs"}))
    assert_empty advisories({"runs_dir" => "../.giraffe/runs"})
  end

  def test_in_tree_runs_dir_without_plugin_manifest_is_clean
    assert_empty advisories({"runs_dir" => "../.giraffe/runs"})
  end
end

class DoctorSandboxCommandAdvisoryTest < Minitest::Test
  include DoctorAdvisoryHelpers

  BLOCKED = [%w[orca plugin test .], %w[npx playwright test], ["bash", "-lc", "cd web && npx cypress run"]].freeze

  def test_sandboxed_browser_and_ipc_commands_warn
    BLOCKED.each do |argv|
      assert_equal ["sandbox_commands"], ids(advisories({"checks" => [argv]}, env: env_with(argv))), argv.inspect
    end
  end

  def test_shell_arguments_after_the_script_do_not_hide_it
    argv = ["sh", "-c", "npx playwright test", "label"]
    assert_equal ["sandbox_commands"], ids(advisories({"checks" => [argv]}, env: env_with(argv)))
  end

  def test_quoted_operators_do_not_start_a_new_command
    argv = ["bash", "-c", "echo 'left | playwright test | right'"]
    assert_empty advisories({"checks" => [argv]}, env: env_with(argv))
  end

  HIDDEN = [["bash", "-c", "-e", "npx playwright test"], ["bash", "-o", "pipefail", "-ec", "npx playwright test"],
            ["bash", "-c", "set -e # don't stop\nnpx playwright test\n: # we're done"],
            ["bash", "-c", "cd web && \\\n  npx playwright test"]].freeze
  SILENT = [["bash", "script.sh", "-c", "npx playwright test"], ["bash", "-c", "true # ; playwright test"]].freeze

  def test_shell_options_comments_and_continuations_are_read_as_the_shell_does
    assert_equal ["playwright"] * HIDDEN.size, HIDDEN.map { |argv| Giraffe::Doctor::BlockedTools.find(argv) }
    assert_equal [nil] * SILENT.size, SILENT.map { |argv| Giraffe::Doctor::BlockedTools.find(argv) }
  end

  def test_unsandboxed_listing_or_sandbox_off_is_clean
    argv = %w[npx playwright test]
    assert_empty advisories({"checks" => [argv], "unsandboxed_checks" => [argv]}, env: env_with(argv))
    assert_empty advisories({"checks" => [argv], "sandbox_checks" => false}, env: env_with(argv))
  end

  def test_a_command_that_only_mentions_a_tool_is_clean
    assert_empty advisories({"checks" => [%w[git grep chrome]]})
  end

  def test_lint_and_spec_command_are_inspected_without_echoing_paths
    tool = stub_bin("playwright")
    rows = advisories({"lint" => [["/bin/echo"]], "spec_command" => [tool, "test", "{spec}"]})
    assert_includes rows.first["detail"], "spec_command (playwright)"
    refute_includes rows.first["detail"], bin_dir
  end

  private

  def env_with(argv)
    stub_bin(argv.first)
    {"PATH" => "#{bin_dir}:#{ENV.fetch('PATH')}"}
  end
end

class DoctorHooksPathAdvisoryTest < Minitest::Test
  include DoctorAdvisoryHelpers

  def test_hooks_path_under_home_warns_with_redacted_path
    run_git(repo, "config", "core.hooksPath", File.join(tmp, "home", ".config", "hooks"))
    rows = advisories(home: File.join(tmp, "home"))
    assert_equal ["hooks_path"], ids(rows)
    assert_includes rows.first["detail"], "~/.config/hooks"
    refute_includes rows.first.values.join(" "), tmp
  end

  def test_refused_hooks_or_disabled_sandbox_is_clean
    run_git(repo, "config", "core.hooksPath", File.join(tmp, "hooks"))
    assert_empty advisories({"checkout_hooks" => "refuse"})
    assert_empty advisories({"sandbox_checks" => false})
  end

  def test_in_repository_hooks_path_is_clean
    run_git(repo, "config", "core.hooksPath", ".githooks")
    assert_empty advisories
  end
end
