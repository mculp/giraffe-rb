# frozen_string_literal: true

require_relative "../run"

module Giraffe
  class Control
    # Restores a Temper-mirrored run into a managed read-only restored/<run_id> folder under runs_dir.
    class Restore
      CONTEXT_REF = /\A[+@A-Za-z0-9._\/-]{1,128}\z/
      TICKET_ID = /\A[A-Z][A-Z0-9_]*-[1-9][0-9]*\z/
      Target = Data.define(:run_id, :context, :ticket) do
        def valid?
          PrGraph::EventLog::UUID.match?(run_id) && CONTEXT_REF.match?(context) && !context.include?("..") &&
            (ticket.nil? || TICKET_ID.match?(ticket))
        end
      end

      def initialize(config) = @config = config

      def call(input)
        target = validate!(input)
        destination = managed_destination(target.run_id)
        return {"status" => "restored", "run_id" => target.run_id, "already_restored" => true} if Run.inspected?(File.join(destination, "run.jsonl"))
        _path, state = Run.restore(target.run_id, where: {context: target.context}, ticket: target.ticket, destination: destination)
        {"status" => "restored", "run_id" => target.run_id, "revision" => state["revision"]}
      end

      private

      attr_reader :config

      def validate!(input)
        raise Refusal, "invalid" unless (input.keys - %w[action run_id context ticket]).empty?
        target = restore_target(input)
        raise Refusal, "invalid" unless target.valid?
        target
      end

      def restore_target(input)
        context = input.fetch("context", nil) || config["context"]
        ticket = input["ticket"].to_s.strip
        Target.new(input["run_id"].to_s, context.to_s.strip, ticket.empty? ? nil : ticket)
      end

      def managed_destination(run_id)
        root = File.join(config["runs_dir"], "restored")
        raise Refusal, "unavailable" if File.symlink?(root)
        File.join(root, run_id)
      end
    end
  end
end
