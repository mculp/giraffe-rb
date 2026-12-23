# frozen_string_literal: true

module Giraffe
  module Steps
    class BotFeedback
      # A person can resolve review threads while a run is stopped with their findings queued for BUILD. So the first
      # step of a resume reads the threads again, and runs BOT-FEEDBACK in BUILD's place when none of those findings is
      # still open. BOT-FEEDBACK itself then decides whether the pull request is clean. A read that fails, or a finding
      # that is still open, leaves the queue as it was.
      class ResumeRecheck
        NODE = "BOT-FEEDBACK"
        KEY = "bot_feedback_recheck"
        SETTLED_STATES = %w[resolved outdated].freeze

        def initialize(run:, services:, schedule:)
          @run, @services, @schedule = run, services, schedule
          @spent = false
        end

        # Whether it opened a BOT-FEEDBACK attempt. Only the first call looks: later findings come from this very process.
        def call(projection)
          first, @spent = !spent, true
          return false unless first && queued?(projection)
          verdict = inspect_live(projection.fetch("current_candidate"))
          run.checkpoint(KEY, value: verdict)
          verdict["outcome"] == "settled" && reopen(verdict)
        end

        private

        attr_reader :run, :services, :schedule, :spent

        def queued?(projection)
          pending = projection.dig("failure_queue", "pending")
          projection["runnable"].include?("BUILD") && pending.any? && pending.all? { |finding| finding["source_node"] == NODE }
        end

        def reopen(verdict)
          note = "Resume re-check · no queued bot finding is still open on #{verdict['candidate_sha'][0, 7]} · running #{NODE} again instead of BUILD"
          schedule.recheck_delivery(NODE, note: note)
          true
        end

        def inspect_live(candidate)
          {"candidate_sha" => candidate}.merge(judge(reconcile(candidate)))
        rescue StandardError => e
          raise if e.is_a?(Cancelled)
          {"candidate_sha" => candidate, "outcome" => "lookup_failed", "error" => Command.tail(PrGraph::ContentScan.redact(e.message))}
        end

        def judge(live)
          open = open_findings(live)
          settled = open.empty? && %w[clean pending].include?(live.fetch("overall"))
          {"outcome" => settled ? "settled" : "open", "open_findings" => open}
        end

        def reconcile(candidate)
          previous, published = %w[bot_feedback publish_manifest].map { |family| context.previous_artifact(family) }
          services.feedback.reconcile(repo: published.dig("repository", "name_with_owner"), pr_number: published.dig("pull_request", "number"),
                                      candidate_sha: candidate, previous: previous, **previous.slice("wake_id", "baseline_at").transform_keys(&:to_sym))
        end

        # An edited comment has a new revision with no decision yet, and stays the finding it was.
        def open_findings(live)
          decisions = live.fetch("ledger").to_h { |entry| [entry.values_at("feedback_id", "revision"), entry["decision"]] }
          live.fetch("feedback").select { |item| active?(item) && finding?(item, decisions: decisions) }.map { |item| item["feedback_id"] }
        end

        def active?(item) = item["remote_state"] == "active" && !SETTLED_STATES.include?(item["resolution_state"])

        def finding?(item, decisions:)
          current, replaced = %w[revision previous_revision].map { |key| decisions[item.values_at("feedback_id", key)] }
          (current || replaced) == "finding"
        end

        def context = StepContext.new(run: run, services: services, node: NODE, attempt: nil)
      end
    end
  end
end
