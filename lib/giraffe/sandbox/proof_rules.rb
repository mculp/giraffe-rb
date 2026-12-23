# frozen_string_literal: true

require "pathname"
require_relative "../proof_root"

module Giraffe
  module Sandbox
    # Proof checkouts sit in the temporary directory, which every check may write to. These rules take the other proofs'
    # checkouts back out of that. They follow the rule that allows it, because a later rule beats an earlier one.
    module ProofRules
      def self.for(checkout)
        place = ProofRoot.place_of(checkout)
        return [] unless place
        [%((deny file-write* (subpath #{place.root.inspect}))), %((allow file-write* (subpath #{place.own.inspect}))), pinned(place.root)]
      end

      # Moving a directory above the root would carry the other checkouts out from under the rule that protects them.
      def self.pinned(root)
        parents = Pathname.new(root).dirname.ascend.map { |path| "(literal #{path.to_s.inspect})" }
        "(deny file-write-unlink #{parents.join(' ')})"
      end
      private_class_method :pinned
    end
  end
end
