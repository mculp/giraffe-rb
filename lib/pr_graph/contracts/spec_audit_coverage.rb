# frozen_string_literal: true

module PrGraph
  module Contracts
    class SpecAuditCoverage
      def initialize(checks:)
        @checks = checks
      end

      def validate_audit!(refs, spec_paths:)
        error_on_duplicates!(refs)
        validate_coverage!(refs, spec_paths: spec_paths) if spec_paths
      end

      def validate_proposal!(refs, spec_paths:)
        error_on_duplicates!(refs)
        validate_coverage!(refs, spec_paths: spec_paths)
      end

      private

      attr_reader :checks

      def error_on_duplicates!(refs)
        duplicates = checks.duplicates(refs)
        checks.fail!("spec_audit lists #{duplicates.join(', ')} more than once; give each path:line one entry") if duplicates.any?
      end

      def validate_coverage!(refs, spec_paths:)
        audited = refs.map { |ref| ref.sub(/:\d+\z/, "") }
        foreign = audited.uniq - spec_paths
        checks.fail!("spec_audit cites spec(s) the candidate did not add or change: #{foreign.join(', ')}") if foreign.any?
        missing = spec_paths - audited
        checks.fail!("spec_audit has no entry for changed spec file(s): #{missing.join(', ')}") if missing.any?
      end
    end
  end
end
