# frozen_string_literal: true

module CoreMinitestFixture
  private attr_reader :dir, :path

  ROOT = File.expand_path("../..", __dir__)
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
    @path = File.join(dir, "fixture_test.rb")
    File.write(path, FIXTURE)
  end

  def teardown = FileUtils.remove_entry(dir)

  private

  def runs_for(reference)
    output, status = Open3.capture2e("ruby", HELPER, reference)
    assert status.success?, output
    output[/^(\d+) runs,/, 1].to_i
  end
end
