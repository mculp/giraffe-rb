# frozen_string_literal: true

require "json"

module Giraffe
  # For steps that only advise. A GitHub call that fails raises an Error, which the step's node turns into a warning; the
  # adapter's own errors would pause the run.
  module GithubFailures
    private

    def on_github
      yield
    rescue PrGraph::ContractError, JSON::ParserError => error
      raise Error, error.message
    end
  end
end
