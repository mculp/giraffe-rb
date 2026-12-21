# frozen_string_literal: true

require_relative "fallback"

module Giraffe
  module Auspecs
    # Where the audit is, and whether the candidate could have written it. The audit says which checks may be left
    # out, so one inside the checkout counts only while it is byte for byte what the base commit holds.
    class AuditFile
      def initialize(config, checkout:)
        @path, @checkout = File.expand_path(config, checkout.root), checkout
      end

      attr_reader :path

      def verify!(base)
        inside = inside_path
        return if inside.nil? || checkout.content(inside, commit: base) == File.binread(path)
        raise Fallback.build("audit_changed", detail: "the audit in the checkout is not the one the base commit holds")
      rescue SystemCallError
        raise Fallback.build("audit_invalid", detail: "the audit file is missing or unreadable")
      end

      private

      attr_reader :checkout

      # Relative to the root, or nil for an audit kept elsewhere. A link counts by where it is as well as by where it
      # leads, because the candidate could point one inside the checkout at any file.
      def inside_path
        parent = File.join(File.realpath(File.dirname(path)), File.basename(path))
        prefix = "#{checkout.root}/"
        [path, parent, File.realpath(path)].find { |place| place.start_with?(prefix) }&.delete_prefix(prefix)
      end
    end
  end
end
