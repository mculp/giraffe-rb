# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "tmpdir"
require_relative "../lib/giraffe/steps/verify/spec_audit"

# Covers NUL-delimited and non-UTF-8 filename handling in SpecAudit#inputs via public SpecAudit#alongside.
class SpecAuditProductionFilesTest < Minitest::Test
  FakeModel = Struct.new(:concurrent?)
  FakeServices = Struct.new(:model)
  FakeGit = Struct.new(:diff_text) do
    def diff(*) = diff_text
  end
  FakeContext = Struct.new(:worktree, :base_sha, :services, :git, :artifact_data) do
    def artifact(*) = artifact_data

    def alongside(_role, inputs:)
      yield inputs
    end
  end

  def test_detect_production_files_reads_spaced_git_paths_via_nul_delimiter
    Dir.mktmpdir("giraffe-spec-audit-git-") do |dir|
      base, head = commit_spaced_file(dir)
      inputs = capture_inputs(dir, base: base, candidate: head)
      assert_equal ["lib/two words.rb"], inputs["production_files"]
    end
  end

  def test_omits_invalid_utf8_and_test_paths_from_production_files
    Dir.mktmpdir("giraffe-spec-audit-utf8-") do |dir|
      raw = "app.rb\0lib/two words.rb\0caf\xE9.rb\0test/app_test.rb\0".b
      inputs = with_stubbed_git_diff(raw) { capture_inputs(dir, base: "a" * 40, candidate: "b" * 40) }
      assert_equal ["app.rb", "lib/two words.rb"], inputs["production_files"]
    end
  end

  private

  def capture_inputs(dir, base:, candidate:)
    ctx = FakeContext.new(dir, base, FakeServices.new(FakeModel.new(true)), FakeGit.new("diff"), nil)
    audit = Giraffe::Steps::Verify::SpecAudit.new(ctx, candidate: candidate, changed_paths: ->(*, **) { ["test/app_test.rb"] })
    audit.alongside { |inputs| inputs }
  end

  def with_stubbed_git_diff(raw)
    original = Open3.method(:capture3)
    Open3.define_singleton_method(:capture3) { |*| [raw, "".b, Struct.new(:success?).new(true)] }
    yield
  ensure
    Open3.define_singleton_method(:capture3, original)
  end

  def commit_spaced_file(dir)
    git(dir, "init", "-q", "-b", "main")
    git(dir, "config", "user.name", "Test")
    git(dir, "config", "user.email", "test@example.test")
    [empty_commit(dir, message: "base"), write_and_commit_spaced(dir)]
  end

  def write_and_commit_spaced(dir)
    FileUtils.mkdir_p(File.join(dir, "lib"))
    File.write(File.join(dir, "lib", "two words.rb"), "class TwoWords; end\n")
    git(dir, "add", "lib/two words.rb")
    git(dir, "commit", "-q", "-m", "spaced")
    git(dir, "rev-parse", "HEAD").strip
  end

  def empty_commit(dir, message:)
    git(dir, "commit", "-q", "--allow-empty", "-m", message)
    git(dir, "rev-parse", "HEAD").strip
  end

  def git(dir, *args)
    out, err, status = Open3.capture3("git", "-C", dir, *args)
    raise "git failed: #{err}" unless status.success?
    out
  end
end
