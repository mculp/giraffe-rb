# frozen_string_literal: true

require_relative "errors"

module Giraffe
  # GitHub hosts the human-authored body. Only the delimited summary is managed by Giraffe.
  module PullRequestSummary
    START = "<!-- giraffe:summary:start -->"
    FINISH = "<!-- giraffe:summary:end -->"

    def self.generate(context, diff, proof: "")
      inputs = {"diff" => diff, "verification" => context.artifact("verification"), "ui_proof_pending" => context.runtime["ui"]}
      context.ask("pr_body", inputs) { |output| [output, wrap(with_proof(output.fetch("body").strip, proof))] }
    end

    def self.with_proof(body, proof)
      proof && !proof.empty? ? "#{body}\n\n#{proof}" : body
    end

    def self.wrap(text)
      raise InvalidOutput, "The generated summary contains a reserved marker." if marked?(text)
      "#{START}\n#{text.strip}\n#{FINISH}"
    end

    def self.replace(body, summary)
      return body.empty? ? summary : "#{body}\n\n#{summary}" unless marked?(body)

      start = body.index(START)
      finish = body.index(FINISH)
      raise Error, "The PR description has incomplete or duplicate Giraffe summary markers." unless valid?(body, start, finish)
      body[0...start] + summary + body[(finish + FINISH.length)..]
    end

    def self.valid?(body, start, finish) = start && finish && start < finish && body.scan(START).one? && body.scan(FINISH).one?
    def self.marked?(text) = text.include?(START) || text.include?(FINISH)
  end
end
