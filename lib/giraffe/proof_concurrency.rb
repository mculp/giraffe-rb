# frozen_string_literal: true

require_relative "errors"

module Giraffe
  # How many of VERIFY's proofs, and of its lint commands, may run at once. A repository whose specs share one database
  # or one port sets this to 1. The environment decides if it has the variable, and otherwise the configuration's
  # check_env does.
  module ProofConcurrency
    VARIABLE = "GIRAFFE_PROOF_CONCURRENCY"
    MAX = 4
    POSITIVE_INTEGER = /\A[1-9][0-9]*\z/

    # A number past MAX means MAX. Anything else that is not a positive integer is refused, since running at full
    # speed after a typo would break exactly the repositories that need this.
    def self.resolve(env: ENV, config: {})
      setting = env.fetch(VARIABLE) { config["check_env"].to_h.fetch(VARIABLE, MAX.to_s) }
      return [setting.to_i, MAX].min if setting.match?(POSITIVE_INTEGER)
      raise Error, "#{VARIABLE} must be a whole number from 1 to #{MAX}, not #{setting.inspect}"
    end
  end
end
