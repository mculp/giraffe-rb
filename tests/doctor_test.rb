# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/doctor_fixture"

class DoctorChecksTest < Minitest::Test
  include DoctorFixture

  def test_valid_config_passes_all_checks_with_structured_shape
    report = doctor(host_os: "darwin24", env: {"PATH" => "#{File.dirname(stub_bin('sandbox-exec'))}:#{ENV.fetch('PATH')}"})
    assert report["ok"]
    assert_equal %w[config repo runs_dir profiles workflows ruby_version target_ruby binaries check_executables sandbox dependencies],
                 report["checks"].map { |row| row["id"] }
    assert report["checks"].all? { |row| row.keys.sort == %w[detail fix id status summary] }
  end

  def test_reports_invalid_config_keys_and_missing_profile_paths_together
    bad = write_valid_config("unknwon_typo" => true, "instructions" => ["../MISSING.md"], "skills" => {"build" => ["../NOPE.md"]})
    report = doctor(path: bad)
    refute report["ok"]
    assert_includes check(report, id: "config")["detail"], "unknwon_typo"
    assert_equal [true, true], %w[MISSING.md NOPE.md].map { |name| check(report, id: "profiles")["detail"].include?(name) }
  end

  def test_ruby_version_and_target_ruby_resolution
    File.write(File.join(repo, ".ruby-version"), "3.3.8\n")
    unresolved = doctor(ruby_version: "3.2.4", env: {"PATH" => ENV.fetch("PATH"), "MISE_DATA_DIR" => File.join(tmp, "empty-mise")}, home: tmp)
    assert_equal %w[fail warn], [check(unresolved, id: "ruby_version")["status"], check(unresolved, id: "target_ruby")["status"]]
    assert_resolved_target_ruby
  end

  def test_sandbox_warnings_and_missing_dependencies_or_executables
    off_report = doctor(path: write_valid_config("build_sandbox" => "off"), host_os: "darwin24")
    linux_report = doctor(host_os: "linux-gnu")
    assert_equal [true, true], [off_report["ok"], linux_report["ok"]]
    assert_equal %w[warn warn], [check(off_report, id: "sandbox")["status"], check(linux_report, id: "sandbox")["status"]]
    assert_missing_deps_and_bins
  end

  private

  def assert_resolved_target_ruby
    mise = File.join(tmp, "mise")
    fake_bin = File.join(mise, "installs", "ruby", "3.3.8", "bin").tap { |dir| FileUtils.mkdir_p(dir) }
    make_executable(File.join(fake_bin, "ruby"), body: "#!/bin/sh\nexit 0\n")
    report = doctor(env: {"PATH" => ENV.fetch("PATH"), "MISE_DATA_DIR" => mise}, home: tmp)
    assert_equal "pass", check(report, id: "target_ruby")["status"]
  end

  def assert_missing_deps_and_bins
    bad_deps = doctor(schemer_loader: -> { raise LoadError, "cannot load such file -- json_schemer" })
    bad_check = doctor(path: write_valid_config("checks" => [["bin/does-not-exist"]]))
    assert_equal %w[fail fail], [check(bad_deps, id: "dependencies")["status"], check(bad_check, id: "check_executables")["status"]]
    assert_includes check(bad_check, id: "check_executables")["detail"], "bin/does-not-exist"
  end
end

class DoctorCliAndControlTest < Minitest::Test
  include DoctorFixture

  def test_cli_doctor_text_and_json_exit_zero_on_pass_and_one_on_fail
    text_out, _err, text_status = run_cli("doctor", "--config", config_path)
    json_out, _err, json_status = run_cli("doctor", "--config", config_path, "--json")
    assert_equal [true, true], [text_status.success?, json_status.success?]
    assert_includes text_out, "Doctor: OK"
    assert JSON.parse(json_out)["ok"]
  end

  def test_cli_doctor_exits_one_on_blocking_failure
    bad = write_valid_config("instructions" => ["../missing-doc.md"])
    out, _err, status = run_cli("doctor", "--config", bad, "--json")
    refute status.success?
    parsed = JSON.parse(out)
    assert_equal [false, "fail"], [parsed["ok"], check(parsed, id: "profiles")["status"]]
  end

  def test_control_doctor_action_returns_structured_diagnostics_even_for_invalid_config
    bad = write_valid_config("bogus_key" => 1)
    out, _err, status = run_cli("control", "--config", bad, stdin: '{"action":"doctor"}')
    parsed = JSON.parse(out)
    assert_equal [true, false, "fail"], [status.success?, parsed["ok"], check(parsed, id: "config")["status"]]
    assert_includes check(parsed, id: "config")["detail"], "bogus_key"
  end

  def test_cli_doctor_without_config_warns_instead_of_crashing
    out, _err, _status = Open3.capture3(RbConfig.ruby, BIN, "doctor", "--json", chdir: tmp)
    parsed = JSON.parse(out)
    assert_equal "warn", check(parsed, id: "config")["status"]
  end

  def test_cli_doctor_auto_discovers_dot_giraffe_config_from_repo_and_subdir
    dot_cfg = write_dot_giraffe_config
    out, _err, status = Open3.capture3(RbConfig.ruby, BIN, "doctor", "--json", chdir: File.join(repo, "docs"))
    parsed = JSON.parse(out)
    assert_equal [true, true, "pass", dot_cfg], [status.success?, parsed["ok"], check(parsed, id: "config")["status"], check(parsed, id: "config")["detail"]]
  end

  def test_gh_missing_warns_when_verify_only_and_fails_when_publishing
    verify_cfg = write_config_as("verify.json", overrides: {"gh_bin" => "/nonexistent/gh", "workflow" => {"finish" => "VERIFY"}})
    publish_cfg = write_config_as("publish.json", overrides: {"gh_bin" => "/nonexistent/gh", "workflow" => {"finish" => "DONE"}})
    assert_equal "warn", check(doctor(path: verify_cfg), id: "binaries")["status"]
    assert_equal "fail", check(doctor(path: publish_cfg), id: "binaries")["status"]
  end

  private

  def write_dot_giraffe_config
    dotdir = File.join(repo, ".giraffe").tap { |dir| FileUtils.mkdir_p(dir) }
    path = File.join(dotdir, "config.json")
    File.write(path, JSON.pretty_generate(base_config.merge("repo" => "..", "runs_dir" => "runs")))
    path
  end
end
