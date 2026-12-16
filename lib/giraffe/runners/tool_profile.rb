# frozen_string_literal: true

require_relative "../errors"

module Giraffe
  module Runners
    # What a call may use beyond reading and editing: shell commands that start with one of a few named prefixes,
    # subagents on a named model, and an effort level. Giraffe's own steps use none of it. A caller that runs a
    # writer which must run the project's checks itself, such as a builder landing straight on main, opts in.
    ToolProfile = Data.define(:bash, :subagents, :effort) do
      def shell? = bash.any?
      def subagents? = !subagents.nil?

      # Claude Code matches "Bash(prefix:*)" against each command in a compound line, so "git status && curl x"
      # is refused unless both parts match.
      def bash_rules = bash.map { |prefix| "Bash(#{prefix}:*)" }
    end

    # A prefix names a program and its leading arguments. Anything that could join, redirect or substitute
    # another command is refused, so a prefix cannot widen into a shell.
    ToolProfile::UNSAFE = /[;&|<>`$(){}\\\n\r*?\[\]!'"]/
    ToolProfile::MODEL = /\A[a-z0-9][a-z0-9.\-\[\]]*\z/
    ToolProfile::EFFORTS = %w[low medium high xhigh max].freeze

    class << ToolProfile
      alias_method :raw_new, :new

      def new(bash: [], subagents: nil, effort: nil)
        validate!(bash: bash, subagents: subagents, effort: effort)
        raw_new(bash: bash.dup.freeze, subagents: subagents, effort: effort)
      end

      # From a configuration hash with string keys, as JSON gives it.
      def from(hash)
        new(bash: hash.fetch("bash", []), subagents: hash["subagents"], effort: hash["effort"])
      end

      private

      def validate!(bash:, subagents:, effort:)
        bash.each { |prefix| validate_prefix!(prefix) }
        raise Error, "subagents must name a model" unless subagents.nil? || subagents.to_s.match?(ToolProfile::MODEL)
        raise Error, "effort must be one of #{ToolProfile::EFFORTS.join(', ')}" unless effort.nil? || ToolProfile::EFFORTS.include?(effort)
      end

      def validate_prefix!(prefix)
        raise Error, "a bash prefix must be a nonempty string" unless prefix.is_a?(String) && !prefix.strip.empty?
        raise Error, "a bash prefix may not hold shell syntax: #{prefix}" if prefix.match?(ToolProfile::UNSAFE)
      end
    end

    ToolProfile::NONE = ToolProfile.new
  end
end
