# frozen_string_literal: true

module PrGraph
  class ContractError < StandardError; end

  # The artifact's author can correct the content that broke its contract.
  module ContentError; end

  class InvalidContent < ContractError
    include ContentError
  end
end
