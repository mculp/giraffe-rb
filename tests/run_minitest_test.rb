# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require_relative "../lib/giraffe/steps/verify/spec_command"
require_relative "support/core_minitest_fixture"

class RunMinitestTest < Minitest::Test
  include CoreMinitestFixture

  def test_a_line_inside_a_test_body_runs_only_that_test
    assert_equal 1, runs_for("#{path}:8")
    assert_equal 1, runs_for("#{path}:16")
  end

  def test_the_def_line_itself_runs_only_that_test
    assert_equal 1, runs_for("#{path}:7")
  end

  def test_a_line_outside_any_test_runs_the_whole_file
    assert_equal 3, runs_for("#{path}:1")
    assert_equal 3, runs_for("#{path}:4")
    assert_equal 3, runs_for("#{path}:6")
  end

  def test_a_missing_or_non_numeric_line_runs_the_whole_file
    assert_equal 3, runs_for(path)
    assert_equal 3, runs_for("#{path}:abc")
    assert_equal 3, runs_for("#{path}:")
  end

  def test_a_commented_out_test_definition_is_ignored
    assert_equal 3, runs_for("#{path}:12")
  end
end

class MinitestSpecCommandTest < Minitest::Test
  include CoreMinitestFixture

  def test_spec_command_keeps_the_python_and_node_branches
    command = File.read(File.join(ROOT, "docs", "giraffe-local.json"))
    assert_includes command, '*.py) exec python3 \"$p\" ;;'
    assert_includes command, "*/worker.test.mjs) exec bash tests/orca_test.sh ;;"
    assert_includes command, '*.mjs) exec node --test \"$p\" ;;'
  end

  def test_spec_command_routes_ruby_files_through_the_helper
    command = File.read(File.join(ROOT, "docs", "giraffe-local.json"))
    assert_includes command, 'if [ \"$1\" != \"$p\" ] && [ -f scripts/run_minitest.rb ]; then exec ruby scripts/run_minitest.rb \"$1\"; else exec ruby \"$p\"; fi ;;'
  end

  def test_spec_command_passes_spec_and_line_to_narrow_minitest_runs
    spec_command = documented_spec_command
    narrowed = Giraffe::Steps::Verify::SpecCommand.new(spec_command).for("#{path}:8")
    assert_line_runs_one_spec(narrowed: narrowed)

    assert_whole_file_runs_three_specs(spec_command: spec_command)

    # A checkout predating scripts/run_minitest.rb falls back to running the Ruby file directly.
    assert_missing_helper_falls_back(narrowed: narrowed)
  end

  private def documented_spec_command
    spec_command = JSON.parse(File.read(File.join(ROOT, "docs", "giraffe-local.json"))).fetch("spec_command")
    assert_includes spec_command, "{spec}:{line}"
    spec_command
  end

  private def assert_line_runs_one_spec(narrowed:)
    output, status = Open3.capture2e(*narrowed, chdir: ROOT)
    assert status.success?, output
    assert_equal 1, output[/^(\d+) runs,/, 1].to_i
  end

  private def assert_whole_file_runs_three_specs(spec_command:)
    whole = Giraffe::Steps::Verify::SpecCommand.new(spec_command).for(path)
    whole_output, whole_status = Open3.capture2e(*whole, chdir: ROOT)
    assert whole_status.success?, whole_output
    assert_equal 3, whole_output[/^(\d+) runs,/, 1].to_i
  end

  private def assert_missing_helper_falls_back(narrowed:)
    fallback_output, fallback_status = Open3.capture2e(*narrowed, chdir: dir)
    assert fallback_status.success?, fallback_output
    assert_equal 3, fallback_output[/^(\d+) runs,/, 1].to_i
  end
end

class MinitestSourceLocationTest < Minitest::Test
  include CoreMinitestFixture

  def test_punctuation_non_ascii_and_endless_test_defs_run_cleanly
    edge_path = File.join(dir, "edge_fixture_test.rb")
    write_test_name_fixture(edge_path: edge_path)

    assert_test_name_locations(edge_path)
  end

  private def assert_test_name_locations(edge_path)
    [4, 7, 8, 11, 12, 15, 16, 19].each { |line| assert_narrow_location(edge_path, line: line) }
    [21, 23, 24].each { |line| assert_fallback_location(edge_path, line: line) }
  end

  private def assert_narrow_location(edge_path, line:)
      assert_equal 1, runs_for("#{edge_path}:#{line}"), "expected narrowed run for line #{line}"
  end

  private def assert_fallback_location(edge_path, line:)
      assert_equal 5, runs_for("#{edge_path}:#{line}"), "expected whole-file fallback for line #{line}"
  end

  TEST_NAME_FIXTURE = <<~RUBY.freeze
      require "minitest/autorun"
      class EdgeFixtureTest < Minitest::Test
        def test_plain
          assert true
        end

        def test_odd?
          assert true
        end

        def test_boom!
          assert true
        end

        def test_café
          assert true
        end

        def test_endless = assert true

        AFTER_ENDLESS = 1

        def self.test_class_helper
          true
        end
      end
    RUBY

  private def write_test_name_fixture(edge_path:)
    File.write(edge_path, TEST_NAME_FIXTURE)
  end

  def test_a_line_inside_an_embedded_ruby_heredoc_runs_the_enclosing_test
    marker = File.join(dir, "ran.txt")
    heredoc_path = File.join(dir, "heredoc_fixture_test.rb")
    write_embedded_heredoc_fixture(heredoc_path: heredoc_path, marker: marker)

    # Line 6 is `assert true` inside the embedded heredoc's `def test_embedded_fake`.
    assert_equal 1, runs_for("#{heredoc_path}:6")
    assert File.exist?(marker), "expected the enclosing outer test to execute, not skip on the fixture's test name"
  end

  EMBEDDED_HEREDOC_FIXTURE = ->(marker:) { <<~RUBY }
      require "minitest/autorun"
      class HeredocFixtureTest < Minitest::Test
        def test_outer_with_fixture
          snippet = <<~INNER
            def test_embedded_fake
              assert true
            end
          INNER
          File.write(#{marker.inspect}, snippet)
          assert_includes snippet, "test_embedded_fake"
        end

        def test_other
          assert true
        end
      end
    RUBY

  private def write_embedded_heredoc_fixture(heredoc_path:, marker:)
    File.write(heredoc_path, EMBEDDED_HEREDOC_FIXTURE.call(marker: marker))
  end
end
