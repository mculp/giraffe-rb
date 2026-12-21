# frozen_string_literal: true

require_relative "audit"
require_relative "audit_file"
require_relative "checkout"
require_relative "plan"
require_relative "plan_check"
require_relative "planner"
require_relative "result"
require_relative "rows"

module Giraffe
  module Auspecs
    # Asks a local Auspecs for a Plan v1 and turns it into a test selection. It never raises for a bad plan: any
    # doubt becomes a Result that says why the full suite has to run.
    class Selector
      def initialize(request, command: Command.new)
        @request, @command = request, command
      end

      def call
        select
      rescue Fallback => error
        Result.full(error.message)
      rescue StandardError => error
        Result.full("adapter_error: #{error.class}")
      end

      private

      attr_reader :request, :command

      def select
        audit_file.verify!(refs.fetch("base"))
        audit = Audit.read(audit_file.path)
        plan = Plan.parse(planner.call(arguments, cwd: checkout.root))
        PlanCheck.new(plan, expected: refs, audit: audit).call
        Result.selected(Rows.new(plan.checks, root: checkout.root).to_a, total: audit.size)
      end

      # The planner is given commits rather than names, so a ref that moves meanwhile cannot change what it plans for.
      def arguments
        ["--root", checkout.root, "--config", audit_file.path, "--base", refs.fetch("base"), "--at", refs.fetch("head"), "--json"]
      end

      def refs = @refs ||= {"base" => checkout.commit(request.base), "head" => checkout.candidate(request.candidate)}
      def audit_file = @audit_file ||= AuditFile.new(request.config, checkout: checkout)
      def checkout = @checkout ||= Checkout.new(request.root, command: command)
      def planner = Planner.new(request.planner, timeout: request.timeout, command: command)
    end
  end
end
