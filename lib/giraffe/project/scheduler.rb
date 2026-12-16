# frozen_string_literal: true

module Giraffe
  module Project
    # Decides which milestone and issue child runs to start next. Adapted from Program#actions, #blocked and
    # #parents_ready in scripts/program.rb, but driven only by recorded child run ids and recorded outcomes,
    # never by globbing for runs by time. Pure: it returns a decision list plus per-item waiting-on reasons.
    class Scheduler
      OUTCOMES = %w[verified draft_pr delivered merged approved].freeze
      DEFAULT_OUTCOME = "merged"
      DEFAULT_LIMIT = 2
      STOPPED = %w[parked failed lost].freeze

      def self.decide(preview:, records: {}, limits: {}) = new(preview: preview, records: records, limits: limits).decide

      def initialize(preview:, records:, limits:)
        @preview = preview.is_a?(Hash) ? preview : {}
        raw = records.is_a?(Hash) ? records : {}
        @milestone_records = raw["milestones"].then { |v| v.is_a?(Hash) ? v : {} }
        @issue_records = raw["issues"].then { |v| v.is_a?(Hash) ? v : {} }
        load_limits(limits.is_a?(Hash) ? limits : {})
      end

      def decide
        reason = refusal
        return {"decisions" => [], "waiting_on" => {}, "refused" => reason} if reason
        prepare_counts
        issues.each { |issue| schedule_issue(issue) }
        {"decisions" => decisions, "waiting_on" => waiting, "refused" => nil}
      end

      private

      attr_reader :preview, :milestone_records, :issue_records, :max_milestones, :max_issues, :max_per_milestone,
                  :decisions, :waiting, :started_milestones, :per_milestone, :issue_count

      def load_limits(limits)
        @max_milestones = limits.fetch("max_active_milestones", DEFAULT_LIMIT)
        @max_issues = limits.fetch("max_active_issues", DEFAULT_LIMIT)
        per = limits.values_at("per_milestone_cap", "max_active_issues_per_milestone").compact.first
        @max_per_milestone = per.nil? ? max_issues : [per, max_issues].min
      end

      def prepare_counts
        @decisions, @waiting = [], {}
        @started_milestones = milestone_ids.select { |id| running_record?(milestone_records[id]) }
        active = issues.select { |i| running_record?(issue_records[i["id"]]) }
        @per_milestone = active.each_with_object(Hash.new(0)) { |i, counts| counts[i["milestone"]] += 1 }
        @issue_count = active.size
      end

      def schedule_issue(issue)
        id, milestone = issue.values_at("id", "milestone")
        return if started?(issue_records[id])
        return waiting[id] = ["milestone #{milestone} is cancelled"] if milestone && state_of(milestone_records[milestone]) == "cancelled"
        return waiting[id] = unmet(id) unless unmet(id).empty?
        record_issue(id, milestone: milestone) if admit_cap?(id, milestone: milestone)
      end

      def record_issue(id, milestone:)
        admit_milestone(milestone)
        @issue_count = issue_count + 1
        per_milestone[milestone] += 1
        decisions << {"action" => "start_issue", "issue" => id, "milestone" => milestone}
      end

      def admit_cap?(id, milestone:)
        reason = milestone_cap_reason(milestone) || issue_cap_reason(milestone)
        return true unless reason
        waiting[id] = [reason]
        false
      end

      def milestone_cap_reason(milestone)
        return unless needs_milestone?(milestone) && started_milestones.size >= max_milestones
        "max_active_milestones (#{max_milestones}) reached"
      end

      def issue_cap_reason(milestone)
        return "max_active_issues (#{max_issues}) reached" if issue_count >= max_issues
        return unless milestone && per_milestone[milestone] >= max_per_milestone
        "milestone #{milestone} issue cap (#{max_per_milestone}) reached"
      end

      def admit_milestone(milestone)
        return unless needs_milestone?(milestone)
        started_milestones << milestone
        decisions << {"action" => "start_milestone", "milestone" => milestone}
      end

      def needs_milestone?(milestone) = milestone && !started_milestones.include?(milestone) && !started?(milestone_records[milestone])

      def refusal
        parts = [missing_refusal, cycle_refusal, outcome_refusal].compact
        parts << "preview is not schedulable" if parts.empty? && preview["schedulable"] == false
        parts.empty? ? nil : "cannot schedule: #{parts.join(' | ')}"
      end

      def missing_refusal = (list = Array(preview["missing_links"])).any? ? "missing links: #{list.map { |m| m['reason'] }.join('; ')}" : nil
      def cycle_refusal = (list = Array(preview["cycles"])).any? ? "cycles: #{list.map { |c| c.join(' -> ') }.join('; ')}" : nil
      def outcome_refusal = (bad = edges.map { |e| e["required"] }.compact - OUTCOMES).any? ? "unknown required outcome: #{bad.uniq.join(', ')}" : nil

      def edges = Array(preview["blockers"]).select { |e| e.is_a?(Hash) }
      def milestone_ids = Array(preview["milestones"]).filter_map { |m| m["id"] if m.is_a?(Hash) }
      def started?(record) = record.is_a?(Hash) && !record["run_id"].nil?
      def state_of(record) = record.is_a?(Hash) ? record["state"] : nil
      def running_record?(record) = started?(record) && state_of(record) == "running"

      def issues
        @issues ||= begin
          membership = milestone_membership
          Array(preview["issues"]).select { |i| i.is_a?(Hash) }.map { |i| {"id" => i["id"], "milestone" => membership[i["id"]]} }
        end
      end

      def milestone_membership
        Array(preview["milestones"]).each_with_object({}) { |m, map| Array(m["issue_ids"]).each { |id| map[id] = m["id"] } }
      end

      def unmet(id) = edges.select { |e| e["blocked"] == id }.filter_map { |edge| unmet_reason(edge) }

      def unmet_reason(edge)
        required = edge["required"].then { |value| value.nil? ? DEFAULT_OUTCOME : value }
        record = issue_records[edge["blocker"]]
        return if started?(record) && Array(record["outcomes"]).include?(required)
        state = started?(record) ? (state_of(record) || "running") : "not started"
        "#{edge['blocker']} is #{state == 'complete' ? "complete without #{required}" : state} (requires #{required})"
      end
    end
  end
end
