# frozen_string_literal: true

module CoreSandboxProfile
  # Stands in for Giraffe::Command: remembers what it was asked to run, and says that it passed.
  private attr_reader :checkout, :command, :darwin_tmp, :home, :old_env, :old_os, :root, :tmp

  class RecordingCommand
    attr_reader :requests
    def initialize = @requests = []

    def capture(argv, **options)
      requests << [argv, options]
      {"status" => 0, "stdout" => "", "stderr" => ""}
    end
  end

  CREDENTIALS = %w[.ssh .aws .config/gh .claude .git-credentials .netrc .npmrc .docker .gnupg .zsh_history .bash_history .config/temper .local/share/temper].freeze
  NOT_MACOS = "sandboxed checks currently require macOS; use an isolated test host and explicitly set sandbox_checks=false elsewhere"

  # A home directory, a temporary directory and a checkout, with HOME and TMPDIR pointing at the first two and a PATH
  # that holds nothing of the home directory. Pretending to be macOS is all it takes to build a command line.
  def setup
    @root = File.realpath(Dir.mktmpdir("giraffe-sandbox-profile-"))
    @old_env, @old_os = ENV.to_h, RbConfig::CONFIG["host_os"]
    configure_sandbox_environment
    @command = RecordingCommand.new
  end

  private def configure_sandbox_environment
    RbConfig::CONFIG["host_os"] = "darwin24"
    @home, @tmp, @checkout, @darwin_tmp = %w[home tmp checkout darwin_tmp].map { |name| File.join(root, name) }
    [home, tmp, checkout, darwin_tmp].each { |dir| FileUtils.mkdir_p(dir) }
    ENV["HOME"], ENV["TMPDIR"], ENV["PATH"] = home, tmp, "/usr/bin"
  end

  def teardown
    ENV.replace(old_env)
    RbConfig::CONFIG["host_os"] = old_os
    FileUtils.remove_entry(root)
  end

  private

  def checks(**config) = Giraffe::Checks.new({"sandbox_checks" => true, "checks" => [%w[true]], "check_timeout" => 30}.merge(config.transform_keys(&:to_s)), command: command, sandbox: Giraffe::Sandbox::Seatbelt.new(-> { darwin_tmp }))
  def execute(*commands, cwd: checkout, network: false, **config) = checks(**config).run(cwd, commands: commands, network: network)
  def ran = command.requests.map(&:first)

  def subpaths(paths) = paths.map { |path| %((subpath "#{path}")) }.join(" ")

  # No network, and writes only in the checkout and the temporary directories. The rules against credentials and the
  # keychain come last, because a later rule beats an earlier one.
  CLOSED_PROFILE_SOURCE = ->(writable:, credentials:) { <<~PROFILE }
      (version 1)
      (allow default)
      (deny network*)
      (deny file-write*)
      (allow file-write* #{writable})
      (deny file-read* #{credentials})
      (deny mach-lookup (global-name "com.apple.SecurityServer") (global-name "com.apple.securityd.xpc") (global-name "com.apple.secd"))
    PROFILE

  def closed_profile(home: self.home, checkout: self.checkout, tmp: self.tmp, darwin: darwin_tmp)
    paths = subpaths([checkout, tmp, *darwin, "/private/tmp", "/dev"])
    CLOSED_PROFILE_SOURCE.call(writable: paths, credentials: credential_paths(home)).chomp
  end

  # The network, and in return none of the home directory but what `readable` lists.
  OPEN_PROFILE_SOURCE = ->(home:, readable:, writable:, credentials:) { <<~PROFILE }
      (version 1)
      (allow default)
      (deny file-read* (subpath "#{home}"))
      (allow file-read-metadata)
      (allow file-read* #{readable})
      (deny file-write*)
      (allow file-write* #{writable})
      (deny file-read* #{credentials})
      (deny mach-lookup (global-name "com.apple.SecurityServer") (global-name "com.apple.securityd.xpc") (global-name "com.apple.secd"))
    PROFILE

  def open_profile(readable, home: self.home, checkout: self.checkout, tmp: self.tmp)
    paths = subpaths([checkout, tmp, darwin_tmp, "/private/tmp", "/dev"])
    OPEN_PROFILE_SOURCE.call(home: home, readable: subpaths(readable), writable: paths, credentials: credential_paths(home)).chomp
  end

  def credential_paths(home) = subpaths(CREDENTIALS.map { |path| "#{home}/#{path}" })

  def profile_with(resolver) = Giraffe::Sandbox::Seatbelt.new(resolver).wrap(%w[true], cwd: checkout)[2]
  def writable_line(profile) = profile.lines.map(&:chomp).find { |line| line.start_with?("(allow file-write*") }
  def beside_the_checkout(home: self.home, checkout: self.checkout) = [checkout, "#{home}/.gitconfig", "#{home}/.config/git"]
end
