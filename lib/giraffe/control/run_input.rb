# frozen_string_literal: true

require_relative "../resume_recovery"

module Giraffe
  class Control
    # The shape of a run command, checked before anything is looked up or locked.
    module RunInput
      EDITS = %w[catalog_nodes propose_edit confirm_edit].freeze
      RECOVERY = %w[keep_edits discard_edits extra_turns].freeze
      ACTOR = /\A[\w .@-]{1,64}\z/

      def self.check!(input, commands:)
        raise Refusal, "invalid" unless commands.include?(input["action"])
        raise Refusal, "invalid" unless %w[id request_id].all? { |key| PrGraph::EventLog::UUID.match?(input[key].to_s) }
        raise Refusal, "invalid" unless input["revision"].is_a?(Integer) && input["revision"].positive?
        check_payload!(input)
      end

      def self.check_payload!(input)
        check_decision!(input)
        check_edit!(input)
        check_resume!(input)
      end

      def self.check_decision!(input)
        return unless %w[answer approve request_changes].include?(input["action"])
        return check_answer!(input) if input["action"] == "answer"
        raise Refusal, "invalid" unless input["question_id"].is_a?(String)
        note!(input["note"]) if input["action"] == "request_changes"
      end

      def self.check_answer!(input)
        return batch_answers!(input) if input.key?("answers")
        raise Refusal, "invalid" unless input["question_id"].is_a?(String)
        answer!(input["answer"])
      end

      def self.batch_answers!(input)
        raise Refusal, "invalid" if input.key?("question_id") || input.key?("answer")
        rows = input["answers"]
        raise Refusal, "invalid" unless rows.is_a?(Array) && rows.size.between?(1, 50)
        rows.each { |row| batch_entry!(row) }
        raise Refusal, "invalid" unless rows.map { |row| row["question_id"] }.uniq.size == rows.size
      end

      def self.batch_entry!(row)
        raise Refusal, "invalid" unless row.is_a?(Hash) && row.keys.sort == %w[answer question_id]
        raise Refusal, "invalid" unless row["question_id"].is_a?(String) && !row["question_id"].strip.empty?
        answer!(row["answer"])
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
        raise Refusal, "invalid" if input["text"] && %w[node_type before].any? { |key| input[key] }
        expected_revision!(input["expected_revision"])
      end

      def self.expected_revision!(value)
        raise Refusal, "invalid" unless value.nil? || (value.is_a?(Integer) && value.positive?)
      end

      def self.text!(value)
        raise Refusal, "invalid" unless value.nil? || (value.is_a?(String) && value.bytesize <= 512)
      end

      def self.check_resume!(input)
        present = RECOVERY.any? { |key| input.key?(key) }
        return unless present
        raise Refusal, "invalid" unless input["action"] == "resume"
        check_recovery_flags!(input)
        extra_turns!(input["extra_turns"])
      end

      def self.check_recovery_flags!(input)
        %w[keep_edits discard_edits].each { |k| raise Refusal, "invalid" unless [nil, true, false].include?(input[k]) }
        raise Refusal, "invalid" if input["keep_edits"] && input["discard_edits"]
      end

      def self.extra_turns!(value)
        return if value.nil?
        raise Refusal, "invalid" unless value.is_a?(Integer) && value.positive? && value <= ResumeRecovery::MAX_TURNS
      end

      private_class_method :check_payload!, :check_decision!, :check_answer!, :batch_answers!, :batch_entry!,
                           :answer!, :note!, :check_edit!, :expected_revision!, :text!, :check_resume!,
                           :check_recovery_flags!, :extra_turns!
    end
  end
end
