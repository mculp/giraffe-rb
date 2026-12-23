# frozen_string_literal: true

require_relative "../runners/claude_tokens"

module Giraffe
  module Eval
    # What a Claude session that never reported its bill is known to have spent, from the usage on each message it
    # streamed. It is a floor: Claude stamps a message's usage before the message is finished, so output is undercounted.
    class ClaudePartialSpend
      def initialize(events, model:)
        @events, @model = events, model
      end

      def usd = messages.sum { |message| price(message) }.to_f.round(8)

      private

      attr_reader :events, :model

      # One message arrives as an event for each of its blocks, every one repeating the usage of the whole.
      def messages
        rows = events.filter_map { |event| event["message"] if event["type"] == "assistant" && event["message"].is_a?(Hash) }
        rows.each_with_index.group_by { |row, index| row.fetch("id", index) }.values.map { |group| group.last.first }
      end

      # A message on a model with no known price adds nothing; its cost stays in the reservation.
      def price(message)
        Runners::ClaudeTokens.new(message["usage"]).estimate(message.fetch("model", model), requests: 1) || 0
      end
    end
  end
end
