# frozen_string_literal: true

require_relative "../branch_name"
require_relative "../errors"

module Giraffe
  class Config
    # Validates the optional branch_prefix setting; never mutates data and never calls git.
    module BranchPrefix
      module_function

      def validate!(data)
        return unless data.key?("branch_prefix")

        prefix = data["branch_prefix"]
        raise Error, "branch_prefix #{BranchName.reason(prefix)}" unless BranchName.valid_prefix?(prefix)
      end
    end
  end
end
