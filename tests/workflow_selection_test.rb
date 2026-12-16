# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require_relative "../lib/giraffe/workflows/selection"

class WorkflowSelectionTest < Minitest::Test
  def setup
    @tree = Dir.mktmpdir("giraffe-selection-test-")
    FileUtils.mkdir_p(File.join(@tree, "tests"))
    File.write(File.join(@tree, "tests", "a_test.rb"), "")
  end

  def teardown = FileUtils.remove_entry(@tree)

  def judge(source, sha: "abc")
    Giraffe::Workflows::Selection.judge(source, name: "tests", current: {"candidate_sha" => sha, "subject" => "s"}, worktree: @tree)
  end

  def source(outputs, **extra)
    {"status" => "completed", "candidate_sha" => "abc", "subject" => "s", "outputs" => {"tests" => outputs}}.merge(extra)
  end

  def test_usable_selection
    entries, code = judge(source([{"path" => "tests/a_test.rb", "reason" => "touches a"}]))
    assert_nil code
    assert_equal ["tests/a_test.rb"], entries.map { |row| row["path"] }
  end

  def test_empty_selection
    assert_equal "selection_empty", judge(source([])).last
  end

  def test_invalid_selections
    ["x", [{"path" => "tests/missing_test.rb", "reason" => "r"}], [{"path" => "../etc/passwd", "reason" => "r"}],
     [{"path" => "tests/a_test.rb"}], [{"path" => "-x", "reason" => "r"}]].each do |value|
      assert_equal "selection_invalid", judge(source(value)).last, value.inspect
    end
  end

  def test_symlinked_directory_escaping_worktree_is_rejected
    outside = Dir.mktmpdir("giraffe-selection-outside-")
    File.write(File.join(outside, "escape_test.rb"), "")
    File.symlink(outside, File.join(@tree, "linked"))
    assert_equal "selection_invalid", judge(source([{"path" => "linked/escape_test.rb", "reason" => "escapes"}])).last
  ensure
    FileUtils.remove_entry(outside) if outside && Dir.exist?(outside)
  end

  def test_unavailable_selection
    assert_equal "selection_unavailable", judge(nil).last
    assert_equal "selection_unavailable", judge(source([], "status" => "failed")).last
    assert_equal "selection_unavailable", judge(source([], "reason_code" => "selection_unavailable")).last
  end

  def test_stale_selection
    assert_equal "selection_stale", judge(source([{"path" => "tests/a_test.rb", "reason" => "r"}]), sha: "def").last
  end
end
