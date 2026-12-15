# frozen_string_literal: true

module Giraffe
  class Control
    # The shape of a run command, checked before anything is looked up or locked.
    module RunInput
      EDITS = %w[catalog_nodes propose_edit confirm_edit].freeze
      ACTOR = /\A[\w .@-]{1,64}\z/

      def self.check!(input, commands)
        raise Refusal, "invalid" unless commands.include?(input["action"])
        raise Refusal, "invalid" unless %w[id request_id].all? { |key| PrGraph::EventLog::UUID.match?(input[key].to_s) }
        raise Refusal, "invalid" unless input["revision"].is_a?(Integer) && input["revision"].positive?
        check_decision!(input)
        check_edit!(input)
      end

      def self.check_decision!(input)
        return unless %w[answer approve request_changes].include?(input["action"])
        raise Refusal, "invalid" unless input["question_id"].is_a?(String)
        return if input["action"] == "approve"
        return note!(input["note"]) if input["action"] == "request_changes"
        answer!(input["answer"])
      end

      def self.answer!(answer)
        raise Refusal, "invalid" unless answer.is_a?(String) && answer.bytesize <= 16_384 && !answer.strip.empty?
        raise Refusal, "sensitive" if PrGraph::ContentScan.violation(answer, answer)
      end

      def self.note!(note)
        return if note.nil?
        raise Refusal, "invalid" unless note.is_a?(String) && note.bytesize <= 4096
        raise Refusal, "sensitive" if PrGraph::ContentScan.violation(note, note)
      end

      def self.check_edit!(input)
        raise Refusal, "invalid" unless input["actor"].nil? || (input["actor"].is_a?(String) && input["actor"].match?(ACTOR))
        return unless EDITS.include?(input["action"])
        %w[node_type before text].each { |key| text!(input[key]) }
        raise Refusal, "invalid" if input["text"] && (input["node_type"] || input["before"])
        expected_revision!(input["expected_revision"])
      end

      def self.expected_revision!(value)
        raise Refusal, "invalid" unless value.nil? || (value.is_a?(Integer) && value.positive?)
      end

      def self.text!(value)
        raise Refusal, "invalid" unless value.nil? || (value.is_a?(String) && value.bytesize <= 512)
      end
    end
  end
end
