# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "open3"
require "json"
require "fileutils"
require_relative "../lib/giraffe/config"
require_relative "../lib/giraffe/run"
require_relative "../lib/giraffe/runs"
require_relative "support/observer_run_fixture"

module RunsCliHelper
  include ObserverRunFixture

  BIN = File.expand_path("../bin/giraffe", __dir__)

  def giraffe(*args, chdir: dir)
    Open3.capture3(RbConfig.ruby, BIN, "runs", *args, chdir: chdir)
  end

  def json(*args) = JSON.parse(giraffe(*args, "--json").first)
end

class RunsCliSelectionTest < Minitest::Test
  include RunsCliHelper

  def test_config_runs_dir_is_used_and_runs_dir_flag_overrides_it
    run = start_in(custom)
    start
    body = json("--config", config_file)
    assert_equal [custom, [run.id]], [body["runs_dir"], body["runs"].map { |r| r["run_id"] }]
    assert_equal root, json("--config", config_file, "--runs-dir", root)["runs_dir"]
  end

  def test_default_and_explicit_limit
    22.times { start }
    assert_equal 20, json("--runs-dir", root)["runs"].size
    assert_equal 3, json("--runs-dir", root, "--limit", "3")["runs"].size
  end

  def test_restored_run_is_marked_in_both_outputs
    File.write(Giraffe::LocalStore.sibling(start.path, ".inspected.json"), JSON.generate("read_only" => true))
    start
    assert_equal({true => 1, false => 1}, json("--runs-dir", root)["runs"].map { |r| r["restored"] }.tally)
    assert_match(/\(restored\)/, giraffe("--runs-dir", root).first)
  end

  def test_unreadable_run_does_not_hide_others
    File.write(File.join(start.directory, "run.state.jsonl"), "not JSON")
    good = start
    body = json("--runs-dir", root)
    assert_equal [1, [good.id]], [body["skipped"], body["runs"].map { |r| r["run_id"] }]
  end

  def test_adopted_pr_ticket_without_publication_shows_no_pr
    Giraffe::Run.start(config, ticket: {"id" => "A-1", "title" => "adopt", "adopt_pr" => 42})
    assert_nil json("--runs-dir", root)["runs"].first["pr"]
    assert_match(/\s-\s+\d+s\s*$/, giraffe("--runs-dir", root).first.lines.last)
  end

  private

  def custom = File.join(dir, "custom-store")

  def start_in(path)
    settings = config.data.merge("runs_dir" => path)
    Giraffe::Run.start(Giraffe::Config.new(settings), ticket: {"id" => "C-1", "title" => "t"})
  end

  def config_file
    File.join(dir, "g.json").tap { |path| File.write(path, JSON.generate("repo" => dir, "runs_dir" => custom, "checks" => [["true"]])) }
  end
end

class RunsCliTest < Minitest::Test
  include RunsCliHelper

  def test_lists_runs_newest_first_in_json_shape
    ids = Array.new(3) { start.id }
    body = json("--runs-dir", root)
    assert_equal [root, true], [body["runs_dir"], body["ok"]]
    assert_equal newest_first(ids), body["runs"].map { |r| r["run_id"] }
    refute body.key?("skipped")
  end

  def test_json_row_fields
    start
    row = json("--runs-dir", root)["runs"].first
    assert_equal %w[created_at pr restored run_id status step ticket updated_at], row.keys.sort
    assert_equal({"id" => "DEMO-1", "title" => "A greeting"}, row["ticket"])
    assert_nil row["pr"]
  end

  def test_limit_applies_and_skipped_stays_catalog_wide
    3.times { start }
    File.write(File.join(start.directory, "run.state.jsonl"), "not JSON")
    body = json("--runs-dir", root, "--limit", "1")
    assert_equal [1, 1], [body["runs"].size, body["skipped"]]
    assert_includes giraffe("--runs-dir", root).first, "1 unreadable"
  end

  def test_human_table_has_short_id_title_and_dash_for_missing_pr
    run = start
    out = giraffe("--runs-dir", root).first
    assert_includes out, run.id[0, 8]
    assert_includes out, "DEMO-1: A greeting"
    assert_match(/\s-\s+\d+s\s*$/, out.lines.last)
  end

  def test_default_dir_is_pwd_giraffe_runs_and_missing_dir_is_empty_and_not_created
    assert_equal [], json["runs"]
    assert_equal "No runs found in #{File.realpath(dir)}/.giraffe/runs.\n", giraffe.first
    refute File.exist?(File.join(dir, ".giraffe"))
  end

  def test_listing_writes_nothing
    start
    before = files
    giraffe("--runs-dir", root)
    giraffe("--runs-dir", root, "--json")
    assert_equal before, files
  end

  def test_invalid_flags_fail_with_a_single_line_error
    start
    [%w[--limit 0], %w[--limit -2], %w[--limit abc], %w[--bogus]].each do |args|
      assert_clean_failure(giraffe(*args, "--runs-dir", root))
    end
  end

  def test_missing_config_fails_instead_of_falling_back_to_default_dir
    FileUtils.mkdir_p(File.join(dir, ".giraffe"))
    FileUtils.cp_r(root, File.join(dir, ".giraffe", "runs")) if File.exist?(root)
    assert_clean_failure(giraffe("--config", File.join(dir, "nope.json")))
  end

  def test_limit_on_another_command_is_rejected
    _out, err, status = Open3.capture3(RbConfig.ruby, BIN, "doctor", "--limit", "3", chdir: dir)
    refute status.success?
    assert_includes err, "--limit requires runs"
  end

  private

  def newest_first(ids)
    created = Giraffe::Observer.new(root).read["runs"].to_h { |r| [r["run_id"], r["created_at"]] }
    ids.sort_by { |id| [created[id], id] }.reverse
  end

  def assert_clean_failure(result)
    _out, err, status = result
    refute status.success?
    refute_match(/\.rb:\d+/, err)
    assert_equal 1, err.lines.size
  end
end

class RunsRowTest < Minitest::Test
  def test_failed_detail_read_falls_back_to_catalog_row
    row = {"run_id" => "r1", "ticket" => {"id" => "T", "title" => "x"}, "status" => "running", "created_at" => "2026-01-01T00:00:00Z"}
    observer = Object.new
    def observer.read(_id) = raise(Giraffe::Error, "boom")
    result = Giraffe::Runs::Row.build(row, observer: observer)
    assert_equal ["-", "2026-01-01T00:00:00Z", nil], [result.step, result.updated_at, result.pr]
  end

  def test_publication_links_step_updated_and_restored
    gh = build("nodes" => nodes, "events" => [{"ts" => "2026-01-01T00:05:00Z"}], "publication" => publication(true))
    assert_equal ["BUILD", "https://github.com/a/b/pull/7", "2026-01-01T00:05:00Z", true], [gh.step, gh.pr, gh.updated_at, gh.restored]
  end

  def test_non_github_publication_and_last_completed_step
    other = build("nodes" => nodes.take(1), "publication" => publication(false))
    assert_equal ["PLAN", "a/b#7"], [other.step, other.pr]
  end

  def test_elapsed_formatting
    f = Giraffe::Runs::Table.method(:elapsed)
    assert_equal %w[0s 59s 1m 59m 1h 23h 1d 3d 0s], [-5, 59.9, 60, 3599, 3600, 86_399, 86_400, 3 * 86_400, 0].map { |s| f.call(s) }
  end

  private

  def nodes = [{"id" => "PLAN", "status" => "completed"}, {"id" => "BUILD", "status" => "running"}]
  def publication(github) = {"repository" => "a/b", "number" => 7, "github_com" => github}

  def build(snapshot)
    row = {"run_id" => "r1", "ticket" => {"id" => "T", "title" => "x"}, "status" => "running", "created_at" => "2026-01-01T00:00:00Z", "restored" => true}
    observer = Object.new
    observer.define_singleton_method(:read) { |_id| {"run" => snapshot} }
    Giraffe::Runs::Row.build(row, observer: observer)
  end
end
