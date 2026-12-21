# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "tmpdir"

# A small git checkout with an audit, and a stand-in planner that prints whatever plan a test gives it.
module AuspecsFixture
  TESTS = %w[test/cart_test.rb test/smoke_test.rb test/tax_test.rb].freeze
  AUDIT = {"checks" => [{"id" => "cart", "path" => TESTS[0]}, {"id" => "smoke", "path" => TESTS[1], "always" => true},
                        {"id" => "tax", "path" => TESTS[2]}]}.freeze
  IDENTITY = %w[-c user.name=Fixture -c user.email=fixture@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null].freeze
  SMOKE = {"id" => "smoke", "path" => TESTS[1], "reasons" => [{"code" => "always-run"}]}.freeze
  CART = {"id" => "cart", "path" => TESTS[0],
          "reasons" => [{"code" => "import", "path" => "lib/cart.rb", "via" => [TESTS[0], "lib/cart.rb"]}]}.freeze

  # Answers the adapter's two kinds of command in process, for tests of what it makes of a plan.
  class CannedCommand
    def initialize(commits, plan:)
      @commits, @plan = commits, plan
    end

    def capture(argv, **)
      return {"status" => 0, "stdout" => plan, "stderr" => ""} unless argv.first == "git"
      {"status" => 0, "stdout" => "#{commits.fetch(argv.last)}\n", "stderr" => ""}
    end

    private

    attr_reader :commits, :plan
  end

  def setup
    @home = File.realpath(Dir.mktmpdir("giraffe-auspecs-test-"))
    @environment = ENV.to_h
    ENV.delete_if { |name, _| name.start_with?("NODE_") }
    make_checkout
    write_audit(AUDIT)
  end

  def teardown
    ENV.replace(environment)
    FileUtils
.remove_entry(home)
  end

  private

  attr_reader :home, :environment

  def search_path = environment.fetch("PATH")

  def tree = File.join(home, "tree")
  def bin = File.join(home, "bin")
  def audit = File.join(home, "audit.json")
  def base = @base ||= git("rev-parse", "HEAD~1")
  def head = @head ||= git("rev-parse", "HEAD")
  def write_audit(document) = File.write(audit, JSON.generate(document))

  def make_checkout
    [bin, File.join(tree, "test")].each { |directory| FileUtils.mkdir_p(directory) }
    TESTS.each { |path| File.write(File.join(tree, path), "") }
    git("init", "-q")
    %w[base candidate].each { |name| commit(name) }
  end

  def commit(name)
    git("add", "-A")
    git(*IDENTITY, "commit", "-q", "--allow-empty", "-m", name)
  end

  def git(*args)
    output, status = Open3.capture2e("git", "-C", tree, *args)
    assert status.success?, output
    output.strip
  end

  # The body runs in the checkout, as the planner does, with $here naming the directory its files are in.
  def install(name, body:)
    path = File.join(bin, name)
    File.write(path, "#!/bin/sh\nhere='#{bin}'\n#{body}\n")
    File.chmod(0o755, path)
    ENV["PATH"] = "#{bin}#{File::PATH_SEPARATOR}#{search_path}"
  end

  # A planner under the given name that notes its arguments and prints the plan.
  def install_plan(document, name: "auspecs")
    File.write(File.join(bin, "plan.json"), document.is_a?(String) ? document : JSON.generate(document))
    install(name, body: "printf '%s\\n' \"$@\" > \"$here/arguments\"\ncat \"$here/plan.json\"")
  end

  def canned(document)
    text = document.is_a?(String) ? document : JSON.generate(document)
    CannedCommand.new({"--show-toplevel" => tree, "HEAD~1^{commit}" => base, "HEAD^{commit}" => head}, plan: text)
  end

  def planner_arguments = File.readlines(File.join(bin, "arguments"), chomp: true)

  def plan(**changes)
    refs = {"mode" => "commit", "base" => base, "head" => head, "mergeBase" => base}
    {"version" => 1, "refs" => refs, "fingerprint" => "f" * 64, "mode" => "selected", "totalChecks" => 3, "fallback" => [],
     "selectedChecks" => [CART, SMOKE]}.merge(changes.transform_keys(&:to_s))
  end

  def pinned(**changes) = plan.fetch("refs").merge(changes.transform_keys(&:to_s))
end
