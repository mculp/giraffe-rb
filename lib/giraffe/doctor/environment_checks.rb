# frozen_string_literal: true

require "rbconfig"
require_relative "../sandbox/target_ruby"
require_relative "binary_checks"
require_relative "check"

module Giraffe
  class Doctor
    # Checks Ruby runtime, target repository Ruby resolution, required binaries, sandbox availability, and gems.
    class EnvironmentChecks
      def initialize(state:, options: {})
        @state, @options = state, options
        @target_ruby = Sandbox::TargetRuby.new(cwd: state.repo, env: env, home: home)
        @binaries = BinaryChecks.new(state: state, path_dirs: effective_path)
      end

      def call
        [ruby_version_check, target_ruby_check, *binaries.call, sandbox_check, dependencies_check]
      end

      private

      attr_reader :state, :options, :target_ruby, :binaries

      def env = options.fetch(:env, ENV)
      def home = options.fetch(:home, Dir.home)
      def ruby_version = options.fetch(:ruby_version, RUBY_VERSION)
      def host_os = options.fetch(:host_os, RbConfig::CONFIG["host_os"])
      def schemer_loader = options.fetch(:schemer_loader) { -> { require "json_schemer" } }
      def config_data = state.config_data

      def ruby_version_check
        major, minor = ruby_version.split(".").map(&:to_i)
        return Check.pass("ruby_version", summary: "Ruby #{ruby_version} meets >= 3.3 requirement") if major > 3 || (major == 3 && minor >= 3)
        Check.fail("ruby_version", summary: "Ruby #{ruby_version} is below 3.3", detail: "Giraffe requires Ruby >= 3.3", fix: "Install or activate Ruby 3.3+")
      end

      def target_ruby_check
        version = target_ruby.version
        return Check.pass("target_ruby", summary: "No pinned Ruby version file in repository") unless version
        bindir = target_ruby.bin_dir
        return Check.pass("target_ruby", summary: "Pinned Ruby #{version} resolved", detail: File.join(bindir, "ruby")) if bindir
        unresolved_ruby_warn(version)
      end

      def unresolved_ruby_warn(version)
        Check.warn("target_ruby", summary: "Pinned Ruby #{version} could not be resolved",
                                  detail: "Repository pins Ruby #{version} in #{state.repo} but no installed binary was found",
                                  fix: "Install Ruby #{version} via mise, rbenv, asdf, chruby, or rvm")
      end

      def sandbox_check
        mode = config_data&.fetch("build_sandbox", "standard") || "standard"
        return non_macos_sandbox_warn(mode) unless host_os.include?("darwin")
        return Check.warn("sandbox", summary: "BUILD sandbox is off", detail: "build_sandbox is set to off", fix: "Set build_sandbox to standard or strict") if mode == "off"
        return Check.pass("sandbox", summary: "macOS sandbox-exec available (build_sandbox=#{mode})") if sandbox_exec_available?
        Check.fail("sandbox", summary: "sandbox-exec not found on macOS", detail: "macOS Seatbelt sandboxing requires sandbox-exec", fix: "Ensure /usr/bin/sandbox-exec is available")
      end

      def non_macos_sandbox_warn(mode)
        Check.warn("sandbox", summary: "macOS sandbox-exec unavailable on #{host_os}",
                              detail: "build_sandbox=#{mode}; Seatbelt sandboxing is macOS-only",
                              fix: "Use an isolated host with sandbox_checks=false on non-macOS")
      end

      def sandbox_exec_available? = executable_file?("/usr/bin/sandbox-exec") || binaries.on_path?("sandbox-exec")

      def dependencies_check
        schemer_loader.call
        Check.pass("dependencies", summary: "json_schemer is loadable")
      rescue LoadError => error
        Check.fail("dependencies", summary: "json_schemer could not be loaded", detail: error.message, fix: "Run bundle install")
      end

      def effective_path
        [target_ruby.bin_dir, *env["PATH"].to_s.split(File::PATH_SEPARATOR)].compact.reject(&:empty?)
      end

      def executable_file?(path) = File.file?(path) && File.executable?(path)
    end
  end
end
