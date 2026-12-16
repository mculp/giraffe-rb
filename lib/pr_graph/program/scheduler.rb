# frozen_string_literal: true

require_relative "prompts"

module PrGraph
  module Programs
    class Scheduler
      def initialize(plan, state:, now:, journal:)
        @plan, @state, @now, @journal = plan, state, now, journal
        @prompts = Prompts.new(plan)
      end

      def states = state.states

      def actions
        capacity = Capacity.new(states.values, plan: plan)
        tickets.filter_map do |ticket|
          action = choose(ticket, status: states.fetch(ticket["id"]))
          action if action && capacity.reserve
        end
      end

      def reopen(id, reason:)
        ticket = ticket_by_id(id) || raise(Program::ProgramError, "#{id} is not in the plan")
        status = states.fetch(id)
        ensure_reopenable!(id, status: status, reason: reason)
        base = Base.new(status["base_ref"], status["base_sha"])
        build_action(id, kind: "reopen", base: base, reason: reason).merge("prompt" => prompts.reopen(ticket, status: status, reason: reason))
      end

      private

      Base = Data.define(:ref, :sha)
      Rebase = Data.define(:base, :reason)

      attr_reader :plan, :state, :now, :journal, :prompts

      def tickets = plan.fetch("tickets")
      def ticket_by_id(id) = tickets.find { |ticket| ticket["id"] == id }
      def root_base = "origin/#{plan['base']}"
      def branch_ref(id) = "origin/#{ticket_by_id(id)['branch']}"

      def choose(ticket, status:)
        case status["state"]
        when "ready" then start(ticket, kind: "start")
        when "lost" then start(ticket, kind: "relaunch") if status["relaunches"].zero? && status["last_kind"] != "reopen"
        when "done" then rebase(ticket, status: status)
        end
      end

      def start(ticket, kind:)
        parent = ticket["blocked_by"].find { |id| states.fetch(id)["state"] != "merged" }
        base = parent ? Base.new(branch_ref(parent), states.fetch(parent)["sha"]) : Base.new(root_base, nil)
        action = build_action(ticket["id"], kind: kind, base: base)
        action.merge("prompt" => prompts.child(ticket, base: base, parent: parent))
      end

      def rebase(ticket, status:)
        return if launched_recently?(ticket["id"])
        change = rebase_needed(ticket, status: status)
        return unless change
        build_action(ticket["id"], kind: "rebase", base: change.base)
          .merge("prompt" => prompts.rebase(ticket, status: status, change: change))
      end

      # The stacked parent may merge or push a replacement candidate while the child is running.
      def rebase_needed(ticket, status:)
        id = ticket["blocked_by"].find { |parent| status["base_ref"] == branch_ref(parent) }
        parent = states.fetch(id) if id
        return Rebase.new(Base.new(root_base, nil), "#{id} merged") if parent && parent["state"] == "merged"
        return Rebase.new(Base.new(status["base_ref"], parent["sha"]), "#{id} pushed #{parent['sha'][0, 12]}") if parent_moved?(parent, status: status)
        Rebase.new(Base.new(*status.values_at("base_ref", "base_sha")), "the PR conflicts with #{status['base_ref']}") if status.dig("live", "mergeable") == "CONFLICTING"
      end

      def parent_moved?(parent, status:)
        parent && parent["sha"] && parent["sha"] != status["base_sha"]
      end

      def build_action(id, kind:, base:, reason: nil)
        action = {"ticket" => id, "kind" => kind, "base_ref" => base.ref, "base_sha" => base.sha}
        reason ? action.merge("reason" => reason) : action
      end

      def launched_recently?(id)
        last = journal.launches(id).last
        last && now.call - Time.parse(last["at"]) < Program::LAUNCH_GRACE
      end

      def ensure_reopenable!(id, status:, reason:)
        unless status["state"] == "parked" || (%w[published done].include?(status["state"]) && status["pr"])
          raise Program::ProgramError, "#{id} is #{status['state']}; only a parked child, or a published or done child with a PR, can be reopened"
        end
        raise Program::ProgramError, "#{id} was launched in the last #{Program::LAUNCH_GRACE / 60} minutes" if launched_recently?(id)
        raise Program::ProgramError, "a reopen needs a reason" if reason.to_s.strip.empty?
      end
    end

    class Capacity
      def initialize(states, plan:)
        @building = states.count { |row| %w[launching building].include?(row["state"]) }
        @open = states.count { |row| Program::OPEN.include?(row["state"]) }
        @max_building, @max_open = plan.values_at("max_building", "max_open")
      end

      def reserve
        return false if building >= max_building || open >= max_open
        @building = building + 1
        @open = open + 1
        true
      end

      private

      attr_reader :building, :open, :max_building, :max_open
    end
  end
end
