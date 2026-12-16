# frozen_string_literal: true

require "open3"

module PrGraph
  module Seed
    class Invocation
      Receipt = Data.define(:command, :stdout, :stderr, :exit_status, :error)
      Approval = Data.define(:approved_sha, :command) do
        def verify!(sha)
          raise SeedContract::SeedError, "seed script approval SHA is required" if approved_sha.to_s.empty?
          raise SeedContract::SeedError, "seed script approval SHA does not match the prepared script" unless approved_sha == sha
          raise SeedContract::SeedError, "seed runner command is required" unless command.is_a?(Array) && command.any?
          raise SeedContract::SeedError, "seed runner command contains an invalid argument" unless command.all? { |part| valid_argument?(part) }
        end

        private

        def valid_argument?(value) = value.is_a?(String) && !value.empty? && !value.include?("\0")
      end

      def self.default_runner
        lambda do |command, script|
          stdout, stderr, status = Open3.capture3(*command, script)
          [stdout, stderr, status.exitstatus]
        end
      end

      def initialize(runner = self.class.default_runner) = @runner = runner

      def call(command, script:)
        result = runner.call(command, script)
        raise SeedContract::SeedError, "seed command runner returned an invalid result" unless result.is_a?(Array) && result.length == 3
        receipt = Receipt.new(command, *result, nil)
        validate!(receipt)
        receipt
      end

      private

      attr_reader :runner

      def validate!(receipt)
        raise SeedContract::SeedError, "seed command runner stdout must be a string" unless receipt.stdout.is_a?(String)
        raise SeedContract::SeedError, "seed command runner stderr must be a string" unless receipt.stderr.is_a?(String)
        return if receipt.exit_status.nil? || receipt.exit_status.is_a?(Integer)
        raise SeedContract::SeedError, "seed command runner exit status must be an integer or null"
      end
    end

    class InvocationRecord
      def initialize(command, receipt: nil, count: 0)
        @command, @receipt, @count = command, receipt, count
      end

      def to_h
        {"command" => sanitized, "exit_status" => receipt&.exit_status, "invocation_count" => count,
         "stdout_sha256" => digest(receipt&.stdout), "stderr_sha256" => digest(receipt&.stderr)}
      end

      private

      attr_reader :command, :receipt, :count

      def digest(value)
        Digest::SHA256.hexdigest(value) if value
      end

      def sanitized
        redaction = ArgumentRedaction.new
        Array(command).map { |part| redaction.apply(part) }
      end
    end

    class ArgumentRedaction
      ASSIGNMENT = /\A(?:access[-_]?token|authorization|cookie|password|secret|token)=/i
      FLAG = /\A--?(?:access[-_]?token|authorization|cookie|password|secret|token)\z/i

      def apply(part)
        return redact_argument if redact_next
        @redact_next = part.match?(FLAG)
        part.match?(ASSIGNMENT) ? part.sub(/=.*/, "=[REDACTED]") : part
      end

      private

      attr_reader :redact_next

      def redact_argument
        @redact_next = false
        "[REDACTED]"
      end
    end
  end
end
