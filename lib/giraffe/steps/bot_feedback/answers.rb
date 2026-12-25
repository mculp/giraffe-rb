# frozen_string_literal: true

module Giraffe
  module Steps
    class BotFeedback
      # What each reviewer is told about a finding that is settled on this candidate: the commit that fixed it, or why
      # nothing changed. A fixed thread is then resolved, unless a person has joined it. A declined thread stays open with
      # its reason, for the person who reviews the pull request to judge.
      class Answers
        Answer = Data.define(:item, :text, :identity) do
          def kind = identity.first
          def feedback = item.slice("feedback_id", "revision")
        end
        # A bare @name would notify that person, or give a bot an order.
        MENTION = /(?<![[:alnum:]])@(?=[[:alnum:]])/
        SUBJECT_LIMIT = 80

        def initialize(manifest, candidate:)
          @manifest, @candidate = manifest, candidate
          @threads = ReviewThreads.new(manifest)
          @items = manifest.fetch("feedback").to_h { |item| [key(item), item] }
        end

        def all = fixed + declined

        def resolves?(answer)
          answer.kind == "reply" && threads.opens?(answer.item) && !joined?(answer.item["thread_id"])
        end

        private

        attr_reader :manifest, :candidate, :threads, :items

        # One for each commit that fixed the finding.
        def fixed
          rows = settled("fixed").select { |entry, _item| entry["candidate_sha"] == candidate }
          rows.map { |_entry, item| Answer.new(item: item, text: "Addressed in #{candidate}.", identity: ["reply", item["feedback_id"], candidate]) }
        end

        # One for the finding, however many commits follow.
        def declined
          settled("declined").map do |entry, item|
            Answer.new(item: item, text: refusal(item, reason: entry["reason"]), identity: ["decline", item["feedback_id"]])
          end
        end

        def settled(decision)
          entries = manifest["ledger"].select { |entry| entry["decision"] == decision }
          entries.map { |entry| [entry, items[key(entry)]] }.select { |_entry, item| item && answerable?(item) }
        end

        def key(row) = row.values_at("feedback_id", "revision")
        def answerable?(item) = item.dig("author", "classification") == "automated" && item["remote_state"] == "active"

        # A reply in a thread is about that thread. Anywhere else it has to say what it is about.
        def refusal(item, reason:)
          text = "No change made. #{FindingText.masked(reason.to_s)}"
          text = "About \"#{subject(item)}\": #{text}" unless item["thread_id"]
          text.gsub(MENTION, "@\u200B")
        end

        def subject(item) = FindingText.redacted(item["body"]).lines.first.to_s.gsub(/[*#`_]/, "").strip[0, SUBJECT_LIMIT]

        # Giraffe replies from its user's account, so only the marker tells its replies from that person's own.
        def joined?(thread)
          rows = manifest["feedback"].select { |row| row["thread_id"] == thread && row.dig("author", "classification") == "human" }
          rows.any? { |row| !row["body"].to_s.include?(PrGraph::GitHub::FeedbackReply::MARKER) }
        end
      end
    end
  end
end
