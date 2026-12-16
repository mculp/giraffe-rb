# frozen_string_literal: true

require "securerandom"
require "time"

module PrGraph
  module Programs
    class Journal
      def initialize(directory, now:)
        @path = File.join(directory, "program.jsonl")
        @now = now
      end

      def rows
        @rows ||= File.exist?(path) ? File.readlines(path).map { |line| JSON.parse(line) } : []
      end

      def after(offset) = [rows.drop(offset).select { |event| Program::WATCHED.include?(event["e"]) }, rows.length]
      def launches(id) = rows.select { |event| event["e"] == "launch" && event["ticket"] == id }

      def record(event)
        line = JSON.generate(event.transform_keys(&:to_s).merge("at" => now.call.iso8601))
        File.open(path, "a") { |file| append(file, line: line) }
        @rows = nil
      end

      def record_states(states)
        recorded = rows.select { |event| event["e"] == "state" }.to_h { |event| [event["ticket"], event.slice("state", "pr", "detail")] }
        states.each { |id, state| record_change(id, state: state, previous: recorded[id]) }
      end

      private

      attr_reader :path, :now

      def append(file, line:)
        file.flock(File::LOCK_EX)
        file.puts(line)
      end

      def record_change(id, state:, previous:)
        current = %w[state pr detail].to_h { |field| [field, state[field]] }
        record({"e" => "state", "ticket" => id}.merge(current)) unless current == previous
      end
    end

    class Questions
      Question = Data.define(:ticket, :text)
      Answer = Data.define(:question, :text)

      def initialize(journal, default_supervisor:)
        @journal, @default_supervisor = journal, default_supervisor
      end

      def supervisor
        journal.rows.reverse.find { |event| event["e"] == "supervisor" }&.fetch("session") || default_supervisor
      end

      def supervise(session)
        raise Program::ProgramError, "a supervisor needs a session name" if session.to_s.strip.empty?
        journal.record("e" => "supervisor", "session" => session)
      end

      def ask(request)
        raise Program::ProgramError, "a question needs text" if request.text.to_s.strip.empty?
        question = SecureRandom.uuid
        journal.record("e" => "question", "question_id" => question, "ticket" => request.ticket, "text" => request.text)
        {"question_id" => question, "supervisor" => supervisor}
      end

      def answer(request)
        question = open.find { |event| event["question_id"] == request.question }
        raise Program::ProgramError, "no open question #{request.question}" unless question
        raise Program::ProgramError, "an answer needs text" if request.text.to_s.strip.empty?
        journal.record("e" => "answer", "question_id" => request.question, "ticket" => question["ticket"], "text" => request.text)
      end

      def answer_for(question_id)
        raise Program::ProgramError, "no question #{question_id}" unless events("question").any? { |event| event["question_id"] == question_id }
        events("answer").find { |event| event["question_id"] == question_id }
      end

      def open
        answered = events("answer").map { |event| event["question_id"] }
        events("question").reject { |event| answered.include?(event["question_id"]) }
      end

      private

      attr_reader :journal, :default_supervisor

      def events(kind) = journal.rows.select { |event| event["e"] == kind }
    end

    module EventDescription
      FORMATS = {
        "launch" => "%{ticket} launched (%{kind}) on %{base_ref}",
        "question" => "%{ticket} asks %{question_id}: %{text}",
        "answer" => "%{ticket} answered %{question_id}",
        "supervisor" => "supervisor is now %{session}"
      }.freeze

      def self.describe(event)
        return state(event) if event["e"] == "state"
        template = FORMATS[event["e"]]
        format(template, Hash.new("").merge(event.transform_keys(&:to_sym))) if template
      end

      def self.state(event)
        pr = event["pr"] ? " (PR ##{event['pr']})" : ""
        detail = event["detail"].to_s.empty? ? "" : ": #{event['detail']}"
        "#{event['ticket']} is #{event['state']}#{pr}#{detail}"
      end
      private_class_method :state
    end
  end
end
