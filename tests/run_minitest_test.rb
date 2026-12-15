# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require_relative "../lib/giraffe/steps/verify/spec_command"

class RunMinitestTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  HELPER = File.join(ROOT, "scripts", "run_minitest.rb")
  FIXTURE = <<~RUBY
    require "minitest/autorun"
    class FixtureTest < Minitest::Test
      def helper
        1
      end

      def test_one
        assert_equal 1, helper
      end

      # def test_ghost
      #   flunk
      # end

      def test_two
        assert true
      end

      def test_three
        assert true
      end
    end
  RUBY

  def setup
    @dir = Dir.mktmpdir
    @path = File.join(@dir, "fixture_test.rb")
    File.write(@path, FIXTURE)
  end

  def teardown = FileUtils.remove_entry(@dir)

  def runs_for(reference)
    output, status = Open3.capture2e("ruby", HELPER, reference)
    assert status.success?, output
    output[/^(\d+) runs,/, 1].to_i
  end

  def test_a_line_inside_a_test_body_runs_only_that_test
    assert_equal 1, runs_for("#{@path}:8")
    assert_equal 1, runs_for("#{@path}:16")
  end

  def test_the_def_line_itself_runs_only_that_test
    assert_equal 1, runs_for("#{@path}:7")
  end

  def test_a_line_outside_any_test_runs_the_whole_file
    assert_equal 3, runs_for("#{@path}:1")
    assert_equal 3, runs_for("#{@path}:4")
    assert_equal 3, runs_for("#{@path}:6")
  end

  def test_a_missing_or_non_numeric_line_runs_the_whole_file
    assert_equal 3, runs_for(@path)
    assert_equal 3, runs_for("#{@path}:abc")
    assert_equal 3, runs_for("#{@path}:")
  end

  def test_a_commented_out_test_definition_is_ignored
    assert_equal 3, runs_for("#{@path}:12")
  end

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
    spec_command = JSON.parse(File.read(File.join(ROOT, "docs", "giraffe-local.json"))).fetch("spec_command")
    assert_includes spec_command, "{spec}:{line}"
    narrowed = Giraffe::Steps::Verify::SpecCommand.new(spec_command).for("#{@path}:8")
    output, status = Open3.capture2e(*narrowed, chdir: ROOT)
    assert status.success?, output
    assert_equal 1, output[/^(\d+) runs,/, 1].to_i

    whole = Giraffe::Steps::Verify::SpecCommand.new(spec_command).for(@path)
    whole_output, whole_status = Open3.capture2e(*whole, chdir: ROOT)
    assert whole_status.success?, whole_output
    assert_equal 3, whole_output[/^(\d+) runs,/, 1].to_i

    # A checkout predating scripts/run_minitest.rb falls back to running the Ruby file directly.
    fallback_output, fallback_status = Open3.capture2e(*narrowed, chdir: @dir)
    assert fallback_status.success?, fallback_output
    assert_equal 3, fallback_output[/^(\d+) runs,/, 1].to_i
  end

  def test_punctuation_non_ascii_and_endless_test_defs_run_cleanly
    edge_path = File.join(@dir, "edge_fixture_test.rb")
    File.write(edge_path, <<~RUBY)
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

    [4, 7, 8, 11, 12, 15, 16, 19].each do |line|
      assert_equal 1, runs_for("#{edge_path}:#{line}"), "expected narrowed run for line #{line}"
    end
    [21, 23, 24].each do |line|
      assert_equal 5, runs_for("#{edge_path}:#{line}"), "expected whole-file fallback for line #{line}"
    end
  end

  def test_a_line_inside_an_embedded_ruby_heredoc_runs_the_enclosing_test
    marker = File.join(@dir, "ran.txt")
    heredoc_path = File.join(@dir, "heredoc_fixture_test.rb")
    File.write(heredoc_path, <<~RUBY)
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

    # Line 6 is `assert true` inside the embedded heredoc's `def test_embedded_fake`.
    assert_equal 1, runs_for("#{heredoc_path}:6")
    assert File.exist?(marker), "expected the enclosing outer test to execute, not skip on the fixture's test name"
  end
end
