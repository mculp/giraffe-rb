# frozen_string_literal: true

require_relative "../errors"

module Giraffe
  module Runners
    # What a call may use beyond reading and editing: shell commands that start with one of a few named prefixes,
    # any command inside Claude Code's sandbox, or an unsandboxed shell when build_sandbox is "off"; subagents on a
    # named model; and an effort level. BUILD's writer gets the shell configured for config["shell_roles"]. A caller
    # that runs a writer which must run the project's checks itself, such as a builder landing straight on main, opts
    # in to the rest.
    ToolProfile = Data.define(:bash, :subagents, :effort, :sandbox) do
      def shell? = bash.any? || unrestricted_shell?
      def subagents? = !subagents.nil?
      def sandboxed? = sandbox.is_a?(Hash)
      def unsandboxed? = sandbox == :off
      def unrestricted_shell? = sandboxed? || unsandboxed?

      # Claude Code matches "Bash(prefix:*)" against each command in a compound line, so "git status && curl x"
      # is refused unless both parts match. A BUILD shell runs any command; git state is checked after every call.
      def bash_rules = unrestricted_shell? ? ["Bash"] : bash.map { |prefix| "Bash(#{prefix}:*)" }
    end

    # A prefix names a program and its leading arguments. Anything that could join, redirect or substitute
    # another command is refused, so a prefix cannot widen into a shell.
    ToolProfile::UNSAFE = /[;&|<>`$(){}\\\n\r*?\[\]!'"]/
    ToolProfile::MODEL = /\A[a-z0-9][a-z0-9.\-\[\]]*\z/
    ToolProfile::EFFORTS = %w[low medium high xhigh max].freeze

    class << ToolProfile
      alias_method :raw_new, :new

      def new(bash: [], subagents: nil, effort: nil, sandbox: nil)
        validate!(bash: bash, subagents: subagents, effort: effort, sandbox: sandbox)
        raw_new(bash: bash.dup.freeze, subagents: subagents, effort: effort, sandbox: sandbox)
      end

      # Any command without Claude Code's sandbox ("build_sandbox": "off"). Git state and credentials remain guarded.
      def unsandboxed = new(sandbox: :off)

      # Any command, in Claude Code's sandbox: writes only in the call's directory, its temporary directory and
      # `writes`; the network only to `domains`; no read of `hidden` but what `readable` opens again inside it. No
      # command may ask to leave the sandbox, and a machine where it cannot start refuses the call rather than
      # running it bare.
      def sandboxed(writes:, domains:, hidden:, readable: [])
        [writes, domains, hidden, readable].each { |list| validate_list!(list) }
        new(sandbox: {"enabled" => true, "failIfUnavailable" => true, "allowUnsandboxedCommands" => false,
                      "filesystem" => {"allowWrite" => writes, "denyRead" => hidden, "allowRead" => readable},
                      "network" => {"allowedDomains" => domains}})
      end

      # From a configuration hash with string keys, as JSON gives it.
      def from(hash)
        new(bash: hash.fetch("bash", []), subagents: hash["subagents"], effort: hash["effort"])
      end

      private

      def validate!(bash:, subagents:, effort:, sandbox:)
        bash.each { |prefix| validate_prefix!(prefix) }
        raise Error, "subagents must name a model" unless subagents.nil? || subagents.to_s.match?(ToolProfile::MODEL)
        raise Error, "effort must be one of #{ToolProfile::EFFORTS.join(', ')}" unless effort.nil? || ToolProfile::EFFORTS.include?(effort)
        raise Error, "sandbox must be nil, :off, or a settings hash" unless sandbox.nil? || sandbox == :off || sandbox.is_a?(Hash)
      end

      def validate_list!(list)
        raise Error, "a sandbox list must hold nonempty strings" unless list.is_a?(Array) && list.all? { |item| item.is_a?(String) && !item.strip.empty? }
      end

      def validate_prefix!(prefix)
        raise Error, "a bash prefix must be a nonempty string" unless prefix.is_a?(String) && !prefix.strip.empty?
        raise Error, "a bash prefix may not hold shell syntax: #{prefix}" if prefix.match?(ToolProfile::UNSAFE)
      end
    end

    ToolProfile::NONE = ToolProfile.new
  end
end
