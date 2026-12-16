# frozen_string_literal: true

require "json"
require_relative "../contracts/spec_audit_contract"

module PrGraph
  module Cli
    class SpecAudit
      USAGE = <<~USAGE
        Usage:
          spec_audit.rb paths <worktree> <base-sha> <candidate-sha>
          spec_audit.rb check <worktree> <base-sha> <candidate-sha> <spec-audit.json>
      USAGE

      def self.call(argv) = new(argv.dup).call

      def initialize(argv)
        @argv = argv
      end

      def call
        run_command(argv.shift || usage!)
      rescue JSON::ParserError => error
        abort_with("ERROR: invalid spec_audit JSON: #{error.message}")
      rescue ContractError, Errno::ENOENT, Errno::EACCES => error
        abort_with("ERROR: #{error.message}")
      end

      private

      attr_reader :argv

      def run_command(command)
        usage! unless %w[paths check].include?(command) && argv.size == (command == "check" ? 4 : 3)
        worktree, base, candidate, audit_path = argv
        paths = SpecAuditContract.changed_spec_paths(worktree, base_sha: base, candidate: candidate)
        return puts(JSON.generate(paths)) if command == "paths"
        puts JSON.generate(check_audit(audit_path, base: base, candidate: candidate, paths: paths))
      end

      def check_audit(audit_path, base:, candidate:, paths:)
        payload = {"spec_audit" => JSON.parse(File.read(audit_path))}
        audit = SpecAuditContract.new.validate!(payload, candidate_sha: candidate, base_sha: base, spec_paths: paths)
        {"specs" => audit["specs"].size, "spec_files" => paths.size}
      end

      def usage! = abort_with(USAGE)

      def abort_with(message)
        warn message
        exit 1
      end
    end
  end
end
