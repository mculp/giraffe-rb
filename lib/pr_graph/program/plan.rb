# frozen_string_literal: true

require "fileutils"
require "json"

module PrGraph
  module Programs
    module Plan
      def self.validate!(plan)
        raise Program::ProgramError, "plan must be a JSON object" unless plan.is_a?(Hash)
        validate_fields!(plan)
        validate_launch!(plan)
        validate_tickets!(plan["tickets"])
        plan
      end

      def self.write(plan, directory:)
        validate!(plan)
        path = File.join(directory, "plan.json")
        raise Program::ProgramError, "program already initialized at #{directory}" if File.exist?(path)
        FileUtils.mkdir_p(directory)
        File.write(path, JSON.pretty_generate(plan))
      end

      def self.validate_fields!(plan)
        missing = Program::PLAN_FIELDS - plan.keys
        raise Program::ProgramError, "plan is missing field(s): #{missing.join(', ')}" if missing.any?
        %w[max_building max_open].each { |field| validate_capacity!(plan[field], field: field) }
      end

      def self.validate_capacity!(value, field:)
        raise Program::ProgramError, "#{field} must be a positive integer" unless value.is_a?(Integer) && value.positive?
      end

      def self.validate_launch!(plan)
        raise Program::ProgramError, "launch must contain {prompt_file}" unless plan["launch"].to_s.include?("{prompt_file}")
        return if plan.key?("model") == plan["launch"].include?("{model}")
        raise Program::ProgramError, "model and {model} in launch go together: set both, so every child runs the plan's model, or neither"
      end

      def self.validate_tickets!(tickets)
        raise Program::ProgramError, "tickets must be a non-empty array" unless tickets.is_a?(Array) && tickets.any?
        ids = tickets.map { |ticket| validate_ticket!(ticket) }
        validate_duplicates!(ids)
        tickets.each { |ticket| validate_parents!(ticket, ids: ids) }
        DependencyGraph.new(tickets).check!
      end

      def self.validate_ticket!(ticket)
        missing = Program::TICKET_FIELDS - ticket.keys
        raise Program::ProgramError, "ticket is missing field(s): #{missing.join(', ')}" if missing.any?
        raise Program::ProgramError, "#{ticket['id']} status must be ready or excluded" unless %w[ready excluded].include?(ticket["status"])
        ticket["id"]
      end

      def self.validate_duplicates!(ids)
        duplicates = ids.tally.select { |_, count| count > 1 }.keys
        raise Program::ProgramError, "duplicate ticket(s): #{duplicates.join(', ')}" if duplicates.any?
      end

      def self.validate_parents!(ticket, ids:)
        unknown = ticket["blocked_by"] - ids
        raise Program::ProgramError, "#{ticket['id']} is blocked by ticket(s) outside the plan: #{unknown.join(', ')}" if unknown.any?
      end

      private_class_method :validate_fields!, :validate_capacity!, :validate_launch!, :validate_tickets!,
                           :validate_ticket!, :validate_duplicates!, :validate_parents!
    end

    class DependencyGraph
      def initialize(tickets) = @edges = tickets.to_h { |ticket| [ticket["id"], ticket["blocked_by"]] }

      def check!
        state = {}
        edges.each_key { |id| visit(id, path: [], state: state) }
      end

      private

      attr_reader :edges

      def visit(id, path:, state:)
        raise Program::ProgramError, "dependency cycle: #{(path + [id]).join(' -> ')}" if state[id] == :visiting
        return if state[id] == :done
        state[id] = :visiting
        edges.fetch(id).each { |parent| visit(parent, path: path + [id], state: state) }
        state[id] = :done
      end
    end
  end
end
