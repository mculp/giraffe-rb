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
        inside? ? unchanged!(base) : unlinked!
      rescue SystemCallError
        raise Fallback.build("audit_invalid", detail: "the audit file is missing or unreadable")
      end

      private

      attr_reader :checkout

      def prefix = "#{checkout.root}/"
      def inside? = path.start_with?(prefix)

      def unchanged!(base)
        return if checkout.content(path.delete_prefix(prefix), commit: base) == File.binread(path)
        raise Fallback.build("audit_changed", detail: "the audit in the checkout is not the one the base commit holds")
      end

      # Any link on the way could pass through the checkout, where the candidate decides what it points at.
      def unlinked!
        return if File.realpath(path) == path
        raise Fallback.build("audit_linked", detail: "give the audit's real path, without symbolic links")
      end
    end
  end
end
