# frozen_string_literal: true

require_relative "../run"

module Giraffe
  class Control
    # Restores a Temper-mirrored run into a managed read-only restored/<run_id> folder under runs_dir.
    class Restore
      CONTEXT_REF = /\A[+@A-Za-z0-9._\/-]{1,128}\z/
      TICKET_ID = /\A[A-Z][A-Z0-9_]*-[1-9][0-9]*\z/

      def initialize(config) = @config = config

      def call(input)
        run_id, context, ticket = validate!(input)
        dest = managed_destination(run_id)
        return {"status" => "restored", "run_id" => run_id, "already_restored" => true} if Run.inspected?(File.join(dest, "run.jsonl"))
        _path, state = Run.restore(run_id, where: {context: context}, ticket: ticket, destination: dest)
        {"status" => "restored", "run_id" => run_id, "revision" => state["revision"]}
      end

      private

      def validate!(input)
        raise Refusal, "invalid" unless (input.keys - %w[action run_id context ticket]).empty?
        run_id, context, ticket = input["run_id"].to_s, (input["context"] || @config["context"]).to_s.strip, input["ticket"].to_s.strip
        raise Refusal, "invalid" unless valid_fields?(run_id, context, ticket)
        [run_id, context, ticket.empty? ? nil : ticket]
      end

      def valid_fields?(run_id, context, ticket)
        PrGraph::EventLog::UUID.match?(run_id) && CONTEXT_REF.match?(context) && !context.include?("..") &&
          (ticket.empty? || TICKET_ID.match?(ticket))
      end

      def managed_destination(run_id)
        root = File.join(@config["runs_dir"], "restored")
        raise Refusal, "unavailable" if File.symlink?(root)
        File.join(root, run_id)
      end
    end
  end
end
