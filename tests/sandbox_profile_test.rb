# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "rbconfig"
require "tmpdir"
require_relative "../lib/giraffe/checks"

# Pins, byte for byte, the command line a sandboxed check runs under. That text is all that keeps a candidate's own code
# off the network, out of the home directory's credentials and away from the keychain, so a change to it that no test
# notices is a hole nobody sees. It is reached through Checks with a command runner that only records, so nothing here
# starts sandbox-exec or needs macOS; harness_test.rb runs the real thing.
require_relative "support/core_sandbox_profile"

class SandboxProfileTest < Minitest::Test
  include CoreSandboxProfile

  def test_the_per_user_temporary_directory_follows_the_default_one
    assert_equal %((allow file-write* #{subpaths([checkout, tmp, darwin_tmp, "/private/tmp", "/dev"])})), writable_line(profile_with(-> { darwin_tmp }))
  end

  def test_an_unresolvable_missing_or_non_directory_per_user_directory_adds_nothing
    file = File.join(root, "file")
    File.write(file, "")
    [nil, File.join(root, "missing"), file].each do |result|
      assert_equal %((allow file-write* #{subpaths([checkout, tmp, "/private/tmp", "/dev"])})), writable_line(profile_with(-> { result }))
    end
  end

  def test_a_linked_per_user_directory_is_named_as_it_really_is
    link = File.join(root, "link")
    File.symlink(darwin_tmp, link)
    assert_includes writable_line(profile_with(-> { link })), %((subpath "#{darwin_tmp}"))
    refute_includes writable_line(profile_with(-> { link })), link
  end

  def test_a_per_user_directory_that_is_already_writable_is_listed_once
    assert_equal %((allow file-write* #{subpaths([checkout, tmp, "/private/tmp", "/dev"])})), writable_line(profile_with(-> { tmp }))
  end

  def test_the_resolver_is_asked_for_every_profile
    answers = [nil, darwin_tmp]
    sandbox = Giraffe::Sandbox::Seatbelt.new(-> { answers.shift })
    first, second = 2.times.map { sandbox.wrap(%w[true], cwd: checkout)[2] }
    refute_includes first, darwin_tmp
    assert_includes second, darwin_tmp
  end

  def test_a_per_user_directory_that_is_the_private_tmp_is_listed_once
    assert_equal %((allow file-write* #{subpaths([checkout, tmp, "/private/tmp", "/dev"])})), writable_line(profile_with(-> { "/private/tmp" }))
  end
end

class SandboxConfstrTest < Minitest::Test
  include CoreSandboxProfile

  class Confstr
    attr_reader :queries

    def initialize(&resolve)
      @queries, @resolve = [], resolve
    end

    def confstr(name)
      queries << name
      resolve.call
    end

    private

    attr_reader :resolve
  end

  def test_the_default_resolver_asks_confstr_for_the_per_user_directory
    etc = Confstr.new { darwin_tmp }
    line = writable_line_for(etc)
    assert_equal %((allow file-write* #{subpaths([checkout, tmp, darwin_tmp, "/private/tmp", "/dev"])})), line
    assert_equal [65537], etc.queries
  end

  def test_the_default_resolver_adds_nothing_when_confstr_is_missing_or_fails
    plain = %((allow file-write* #{subpaths([checkout, tmp, "/private/tmp", "/dev"])}))
    assert_equal plain, writable_line_for(Object.new)
    assert_equal plain, writable_line_for(Confstr.new { raise Errno::EINVAL })
    assert_equal plain, writable_line_for(Confstr.new { "" })
  end

  private def writable_line_for(etc)
    sandbox = Giraffe::Sandbox::Seatbelt.new(etc: etc)
    writable_line(sandbox.wrap(%w[true], cwd: checkout)[2])
  end

end

class SandboxNetworkProfileTest < Minitest::Test
  include CoreSandboxProfile

  def test_an_ordinary_check_runs_under_a_profile_that_denies_the_network
    execute(%w[make test])
    assert_equal [["sandbox-exec", "-p", closed_profile, "make", "test"]], ran
  end

  def test_a_check_with_the_network_reads_nothing_of_the_home_directory_but_what_it_needs
    execute(%w[make test], network: true)
    assert_equal [["sandbox-exec", "-p", open_profile(beside_the_checkout), "make", "test"]], ran
  end

  def test_the_tools_on_path_in_the_home_directory_are_readable_with_the_libraries_beside_them
    create_paths_inside_and_outside_home
    configure_mixed_tool_path
    execute(%w[make test], network: true)
    assert_tools_and_libraries_readable
  end

  private def create_paths_inside_and_outside_home
    %W[#{home}/tool/bin #{home}/tool/lib #{home}/other/bin #{root}/home-sibling/bin #{root}/outside/bin].each { |dir| FileUtils.mkdir_p(dir) }
    File.write("#{home}/notadir", "")
    File.symlink("#{home}/tool/bin", "#{home}/linked")
    File.symlink("#{root}/outside/bin", "#{home}/sneaky")
  end

  private def configure_mixed_tool_path
    tools = %W[#{home}/tool/bin #{home}/other/bin #{home}/linked #{home}/sneaky]
    outside = %W[#{root}/home-sibling/bin #{root}/outside/bin /usr/bin]
    invalid = ["#{home}/missing/bin", "#{home}/notadir", "", home]
    ENV["PATH"] = [*tools, *outside, *invalid, "#{home}/tool/bin"].join(":")
  end

  private def assert_tools_and_libraries_readable
    tools = %w[tool/bin other/bin tool/bin tool/bin].map { |dir| "#{home}/#{dir}" }
    libraries = tools.flat_map { |dir| [File.join(File.dirname(dir), "lib"), File.join(File.dirname(dir), "libexec")] }
    # Nothing deduplicates them: this test is here to notice any change in the text, and so it says so.
    assert_equal [["sandbox-exec", "-p", open_profile([*beside_the_checkout, *tools, *libraries]), "make", "test"]], ran
  end

  def test_with_no_path_there_are_no_tools
    ENV.delete("PATH")
    execute(%w[make test], network: true)
    assert_equal [["sandbox-exec", "-p", open_profile(beside_the_checkout), "make", "test"]], ran
  end

  def test_the_network_is_decided_for_each_run_and_applies_to_every_command_in_it
    checks.run(checkout, commands: [%w[a], %w[b]], network: true)
    checks.run(checkout, commands: [%w[c], %w[d]])
    open, closed = open_profile(beside_the_checkout), closed_profile
    assert_equal [["sandbox-exec", "-p", open, "a"], ["sandbox-exec", "-p", open, "b"], ["sandbox-exec", "-p", closed, "c"], ["sandbox-exec", "-p", closed, "d"]], ran
  end

  def test_the_command_is_appended_untouched
    argv = ["sh", "-c", "echo 'a b' \"c\"\n", "", "-p", "(allow network*)"]
    execute(argv)
    assert_equal ["sandbox-exec", "-p", closed_profile, *argv], ran.first
  end
end

class SandboxPathProfileTest < Minitest::Test
  include CoreSandboxProfile

  def test_the_home_directory_the_checkout_and_the_temporary_directory_are_named_as_they_really_are
    use_symlinked_sandbox_paths
    execute(%w[make test], cwd: "#{root}/checkout-link", network: true)
    assert_resolved_profile_paths
  end

  private def use_symlinked_sandbox_paths
    FileUtils.mkdir_p("#{home}/tool/bin")
    %w[home-link checkout-link tmp-link].zip([home, checkout, tmp]).each { |link, target| File.symlink(target, "#{root}/#{link}") }
    ENV["HOME"], ENV["TMPDIR"], ENV["PATH"] = "#{root}/home-link", "#{root}/tmp-link", "#{root}/home-link/tool/bin"
  end

  private def assert_resolved_profile_paths
    readable = [*beside_the_checkout, "#{home}/tool/bin", "#{home}/tool/lib", "#{home}/tool/libexec"]
    assert_equal [["sandbox-exec", "-p", open_profile(readable), "make", "test"]], ran
    assert_equal "#{root}/checkout-link", command.requests.first[1][:cwd], "it still runs where it was told to"
  end

  QUOTED_PATH = <<~'NAME'.chomp
      a \"b\" \\c \#{d} \#$e\nf
    NAME

  # The odd name carries a quote, a backslash, an interpolation and a newline: all of what would end a rule early.
  def test_a_path_is_quoted_the_way_inspect_quotes_it
    odd = File.join(root, "a \"b\" \\c \#{d} \#$e\nf")
    FileUtils.mkdir_p(odd)

    execute(%w[make test], cwd: odd)
    assert_equal [["sandbox-exec", "-p", closed_profile(checkout: "#{root}/#{QUOTED_PATH}"), "make", "test"]], ran
  end

  def test_the_profile_is_built_again_from_the_environment_of_each_run
    sandboxed = checks
    sandboxed.run(checkout, commands: [%w[make]], network: true)
    other = switch_to_new_sandbox_environment
    sandboxed.run(File.join(other, "checkout"), commands: [%w[make]], network: true)
    assert_each_runs_own_profile(other: other)
  end

  private def switch_to_new_sandbox_environment
    other = File.join(root, "other")
    %w[home tmp checkout home/tool/bin].each { |dir| FileUtils.mkdir_p(File.join(other, dir)) }
    ENV["HOME"], ENV["TMPDIR"], ENV["PATH"] = File.join(other, "home"), File.join(other, "tmp"), File.join(other, "home/tool/bin")
    other
  end

  private def assert_each_runs_own_profile(other:)
    home, tools = File.join(other, "home"), File.join(other, "home/tool/bin")
    readable = [File.join(other, "checkout"), "#{home}/.gitconfig", "#{home}/.config/git", tools, File.join(home, "tool/lib"), File.join(home, "tool/libexec")]
    second = open_profile(readable, home: home, checkout: File.join(other, "checkout"), tmp: File.join(other, "tmp"))
    assert_equal [open_profile(beside_the_checkout), second], ran.map { |argv| argv[2] }
  end
end

class SandboxCheckExecutionTest < Minitest::Test
  include CoreSandboxProfile

  def test_a_check_is_not_wrapped_when_the_sandbox_is_off_even_on_a_host_without_one
    RbConfig::CONFIG["host_os"] = "linux-gnu"
    execute(%w[make test], %w[make lint], sandbox_checks: false)
    assert_equal [%w[make test], %w[make lint]], ran
  end

  def test_off_macos_a_sandboxed_check_is_refused_before_anything_runs
    RbConfig::CONFIG["host_os"] = "linux-gnu"
    error = assert_raises(Giraffe::Error) { execute(%w[make test], %w[make lint]) }
    assert_equal NOT_MACOS, error.message
    assert_empty command.requests
  end

  def test_with_nothing_to_run_there_is_nothing_to_refuse
    RbConfig::CONFIG["host_os"] = "linux-gnu"
    assert_empty execute
  end

  def test_a_profile_that_cannot_be_built_never_lets_the_check_run_bare
    assert_raises(Errno::ENOENT) { execute(%w[make test], cwd: File.join(root, "gone")) }
    ENV["HOME"] = File.join(root, "no-home")
    assert_raises(Errno::ENOENT) { execute(%w[make test]) }
    assert_empty command.requests
  end

  def test_the_result_names_the_command_as_declared_not_as_wrapped
    assert_equal [{"command" => %w[make test], "label" => "make test", "exit_code" => 0, "excerpt" => ""}], execute(%w[make test])
  end

  def test_the_wrapped_command_runs_where_and_how_the_bare_one_would
    checks(check_timeout: 7).run(checkout, commands: [%w[make]])
    options = command.requests.first.last
    assert_equal [checkout, true, 7, "1"], [options[:cwd], options[:clean_env], options[:timeout], options[:env]["CI"]]
  end

  def test_without_commands_given_it_runs_the_configured_checks
    checks(checks: [%w[make test], %w[make lint]]).run(checkout)
    assert_equal [%w[make test], %w[make lint]], ran.map { |argv| argv.drop(3) }
  end
end
