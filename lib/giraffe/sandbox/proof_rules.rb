# frozen_string_literal: true

require "pathname"
require_relative "../errors"
require_relative "../proof_root"

module Giraffe
  module Sandbox
    # Proof checkouts sit in the temporary directory, which every check may write to. These rules take the other proofs'
    # checkouts back out of that. They follow the rule that allows it, because a later rule beats an earlier one.
    module ProofRules
      def self.for(cwd)
        place = ProofRoot.place_of(cwd)
        return [] unless place
        root, own = File.realpath(place.root), File.realpath(place.own)
        raise Error, "the working directory leads outside its checkout: #{cwd}" unless File.realpath(cwd).start_with?("#{own}/")
        [%((deny file-write* (subpath #{root.inspect}))), %((allow file-write* (subpath #{own.inspect}))), pinned(own)]
      end

      # Moving a directory above another checkout would carry it out from under the rule that protects it, and moving
      # this proof's own would let something else take its place.
      def self.pinned(own)
        checkout = Pathname.new(own).join(File.basename(own))
        "(deny file-write-unlink #{checkout.ascend.map { |path| "(literal #{path.to_s.inspect})" }.join(' ')})"
      end
      private_class_method :pinned
    end
  end
end
