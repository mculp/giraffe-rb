# frozen_string_literal: true

require "etc"
require "rbconfig"
require "tmpdir"
require_relative "../errors"
require_relative "git_worktree_paths"
require_relative "proof_rules"
require_relative "tool_env"

module Giraffe
  # Ways to confine a check's own code. Only macOS's is written.
  module Sandbox
    # Wraps a command in macOS's sandbox-exec. Its profile is all that stands between a candidate's own code and the
    # rest of the machine: the network, the credentials in the home directory, the keychain, and every place it could
    # write to. So it is built again for every command, from the home directory, PATH and temporary directory as they
    # are then, and nothing about the machine is remembered between commands.
    class Seatbelt
      NOT_MACOS = "sandboxed checks currently require macOS; use an isolated test host and explicitly set sandbox_checks=false elsewhere"
      # macOS's _CS_DARWIN_USER_TEMP_DIR, which Ruby's Etc does not name.
      CS_DARWIN_USER_TEMP_DIR = 65537
      # Everything is allowed but what the rules after these take away, and a later rule beats an earlier one.
      PREAMBLE = ["(version 1)", "(allow default)"].freeze
      # How a process reaches the keychain, which no file rule covers.
      KEYCHAIN = %w[com.apple.SecurityServer com.apple.securityd.xpc com.apple.secd].freeze
      # What in the home directory holds a credential, or a shell history that may hold one.
      CREDENTIALS = %w[.ssh .aws .config/gh .claude .git-credentials .netrc .npmrc .docker .gnupg .zsh_history .bash_history .config/temper .local/share/temper].freeze
      # Git dies without these.
      GIT_CONFIGURATION = %w[.gitconfig .config/git].freeze

      # The command line that runs `argv` in `cwd` under the profile. The network is shut unless asked for.
      def wrap(argv, cwd:, network: false, writes: true)
        raise Error, NOT_MACOS unless macos?
        ["sandbox-exec", "-p", profile(cwd: cwd, network: network, writes: writes), *argv]
      end

      # What it reads can leave, so nothing of the home directory but its checkout, git's configuration, which git dies
      # without, linked-worktree git metadata, and the tools on its PATH with the libraries their links point at. Not all
      # that sits beside them: ~/.cargo/bin and ~/.fly/bin share a directory with those tools' tokens. BUILD's shell reads the same.
      def readable_with_the_network(checkout, home: File.realpath(Dir.home), git_dirs: nil)
        tools = tools_in(home)
        # A linked configuration file is read through its link, so both are named.
        configuration = GIT_CONFIGURATION.map { |path| File.join(home, path) }.flat_map { |path| File.exist?(path) ? [path, File.realpath(path)].uniq : [path] }
        extra = git_dirs.nil? ? linked_git_metadata(checkout, home: home).git_dirs : git_dirs
        [checkout, *configuration, *tools, *libraries_beside(tools), *extra]
      end

      # `resolver` is a callable returning the per-user temporary directory or nil; tests inject one.
      def initialize(resolver = method(:resolve_darwin_temp), etc: Etc)
        @etc, @resolver = etc, resolver
      end

      private

      attr_reader :resolver, :etc

      # BSD mktemp targets this directory whatever TMPDIR says. Asked afresh for every profile, never remembered.
      def darwin_temp
        path = resolver.call
        path && File.directory?(path) ? File.realpath(path) : nil
      end

      def resolve_darwin_temp
        return nil unless etc.respond_to?(:confstr)
        path = etc.confstr(CS_DARWIN_USER_TEMP_DIR)
        path.to_s.empty? || !File.directory?(path) ? nil : File.realpath(path)
      rescue SystemCallError
        nil
      end

      def macos? = RbConfig::CONFIG["host_os"].include?("darwin")

      # Paths are named as they really are: a rule about a link would not cover what it points at.
      def profile(cwd:, network:, writes: true)
        checkout, home = File.realpath(cwd), File.realpath(Dir.home)
        meta = linked_git_metadata(checkout, home: home)
        # Lint and builds need to write in the checkout and the temporary directories, and tools write to the devices.
        # A read-only tool cannot change the checkout or the engine, even when either sits inside a temp dir.
        writable = [(checkout if writes), File.realpath(Dir.tmpdir), darwin_temp, "/private/tmp", "/dev"].compact.uniq
        # The credentials come after the network's rules, so they stay out of whatever those leave readable.
        [*PREAMBLE, *network_rules(network: network, home: home, checkout: checkout, meta: meta),
         *write_rules(allowed: allow_writes(writable, cwd: cwd), checkout: checkout, writes: writes, meta: meta), *credential_rules(home), *keychain_rules].join("\n")
      end

      def network_rules(network:, home:, checkout:, meta:) = network ? home_with_the_network(home: home, checkout: checkout, meta: meta) : ["(deny network*)"]
      def allow_writes(places, cwd:) = ["(allow file-write* #{subpaths(places)})", *ProofRules.for(cwd)]
      def write_rules(allowed:, checkout:, writes:, meta:)
        rules = ["(deny file-write*)", *allowed]
        denied = [*subpaths_list(writes: writes, checkout: checkout, git_dirs: meta.git_dirs), *literals(meta.dot_git ? [meta.dot_git] : [])]
        denied.empty? ? rules : rules + ["(deny file-write* #{denied.join(' ')})"]
      end
      def subpaths_list(writes:, checkout:, git_dirs:)
        paths = [*(writes ? [] : [checkout, ToolEnv::ROOT]), *git_dirs].uniq
        paths.empty? ? [] : [subpaths(paths)]
      end
      def credential_rules(home) = ["(deny file-read* #{subpaths(CREDENTIALS.map { |path| File.join(home, path) })})"]
      def keychain_rules = ["(deny mach-lookup #{KEYCHAIN.map { |name| "(global-name #{name.inspect})" }.join(' ')})"]

      def home_with_the_network(home:, checkout:, meta:)
        reads = [*readable_with_the_network(checkout, home: home, git_dirs: meta.git_dirs), *ToolEnv.readable(home)]
        allows = [subpaths(reads), *literals(meta.read_literals)].join(" ")
        ["(deny file-read* #{subpaths([home])})", "(allow file-read-metadata)", "(allow file-read* #{allows})"]
      end

      def linked_git_metadata(checkout, home:) = GitWorktreePaths.new(checkout, home: home, credentials: CREDENTIALS).metadata
      def literals(paths) = paths.map { |path| "(literal #{path.inspect})" }

      def tools_in(home) = path_directories.select { |dir| dir.start_with?("#{home}/") }
      def path_directories = ENV["PATH"].to_s.split(File::PATH_SEPARATOR).select { |dir| File.directory?(dir) }.map { |dir| File.realpath(dir) }
      def libraries_beside(tools) = tools.flat_map { |dir| %w[lib libexec].map { |name| File.join(File.dirname(dir), name) } }

      def subpaths(paths) = paths.map { |path| "(subpath #{path.inspect})" }.join(" ")
    end
  end
end
