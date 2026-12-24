# frozen_string_literal: true

require_relative "feedback_items"
require_relative "risk_note"

module PrGraph
  module GitHub
    class FeedbackObservation
      IDENTITY_LABELS = ["repository", "pull request", "PR number", "baseline", "author policy"].freeze
      Request = Data.define(:repo, :pr_number, :candidate_sha, :wake_id, :baseline_at, :previous, :decisions)
      Source = Data.define(:repository, :pr, :feedback, :threads)
      Revision = Data.define(:items, :threads, :observed)

      def initialize(transport, threads:, authors:, contract:)
        @transport, @threads, @authors, @contract = transport, threads, authors, contract
      end

      def reconcile(request)
        pull = FeedbackValues.pull(request.repo, number: request.pr_number)
        validate!(request)
        source = read_source(pull, request: request)
        revision = revise(source, previous: request.previous, observed: yield)
        checked_manifest(request, source: source, revision: revision)
      end

      private

      attr_reader :transport, :threads, :authors, :contract

      def validate!(request)
        FeedbackValues.pattern!(request.candidate_sha, label: "candidate SHA", pattern: EventLog::GIT_SHA)
        FeedbackValues.pattern!(request.wake_id, label: "wake identity", pattern: EventLog::UUID)
        FeedbackValues.timestamp!(request.baseline_at, label: "feedback baseline")
        contract.validate!(request.previous) if request.previous
      end

      def read_source(pull, request:)
        repository = transport.get(pull.repository)
        pr = current_pr(pull, candidate: request.candidate_sha)
        verify_identity(request, repo: repository, pr: pr) if request.previous
        snapshot = threads.fetch(pull)
        Source.new(repository, pr, read_items(pull, indexed: snapshot.by_comment), snapshot.threads)
      end

      def current_pr(pull, candidate:)
        pr = transport.get(pull.endpoint)
        FeedbackValues.fail!("pull request head moved to #{pr.dig('head', 'sha')}") unless pr.dig("head", "sha") == candidate
        FeedbackValues.fail!("pull request is not open") unless pr["state"] == "open"
        pr
      end

      def verify_identity(request, repo:, pr:)
        prior = request.previous.values_at("repository_id", "pull_request_id", "pr_number", "baseline_at", "author_policy_version")
        current = [repo["node_id"], pr["node_id"], pr["number"], request.baseline_at, authors.version]
        changed = IDENTITY_LABELS.zip(prior, current).filter_map { |label, was, now| label unless was == now }
        FeedbackValues.fail!("previous feedback identity changed: #{changed.join(', ')}") if changed.any?
      end

      def read_items(pull, indexed:)
        pages = FeedbackPages.new(transport)
        parser = FeedbackItems.new(authors)
        unique!(read_comments(pull, pages: pages, parser: parser, indexed: indexed))
      end

      def read_comments(pull, pages:, parser:, indexed:)
        issue_comments(pull, pages: pages).map { |row| parser.issue_comment(row) } +
          pages.get(pull.reviews).map { |row| parser.review(row) } +
          pages.get(pull.review_comments).map { |row| parser.thread_comment(row, indexed: indexed) }
      end

      # Giraffe's own risk note is not feedback, even when it is posted with a bot's token.
      def issue_comments(pull, pages:) = pages.get(pull.issue_comments).reject { |row| RiskNote.own?(row["body"]) }

      def unique!(items)
        duplicates = items.map { |item| item["feedback_id"] }.tally.select { |_, count| count > 1 }.keys
        FeedbackValues.fail!("duplicate remote feedback identity: #{duplicates.join(', ')}") if duplicates.any?
        items
      end

      def revise(source, previous:, observed:)
        history = FeedbackHistory.new(previous, observed: observed)
        items = history.revisions(source.feedback)
        Revision.new(items, history.threads(source.threads, referenced_by: items), observed)
      end

      def checked_manifest(request, source:, revision:)
        ledger = FeedbackLedger.new(request.previous, decisions: request.decisions, observed: revision.observed).compile(revision.items)
        manifest = manifest_for(request, source: source, revision: revision, ledger: ledger)
        contract.validate!(manifest)
        manifest
      end

      def manifest_for(request, source:, revision:, ledger:)
        {"schema_version" => 1, "author_policy_version" => authors.version, "baseline_at" => request.baseline_at, "observed_at" => revision.observed,
         "repository_id" => source.repository.fetch("node_id"), "pull_request_id" => source.pr.fetch("node_id"),
         "pr_number" => source.pr.fetch("number"), "candidate_sha" => request.candidate_sha, "wake_id" => request.wake_id,
         "overall" => FeedbackLedger.overall(revision.items, ledger: ledger), "feedback" => revision.items, "threads" => revision.threads, "ledger" => ledger}
      end
    end

    class FeedbackHistory
      def initialize(previous, observed:)
        @previous, @observed = previous || {}, observed
      end

      def revisions(items)
        prior = previous.fetch("feedback", []).to_h { |item| [item.fetch("feedback_id"), item] }
        current = items.map { |item| attach(item, prior: prior.delete(item.fetch("feedback_id"))) }
        current.concat(prior.values.map { |item| deleted(item) })
        current.sort_by { |item| item.values_at("kind", "feedback_id") }
      end

      def threads(threads, referenced_by:)
        references = referenced_by.filter_map { |item| item["thread_id"] }.uniq
        indexed = threads.to_h { |thread| [thread.fetch("thread_id"), thread] }
        previous.fetch("threads", []).each { |thread| keep_thread(thread, indexed: indexed, references: references) }
        FeedbackValues.fail!("review comment thread identity disappeared") unless (references - indexed.keys).empty?
        indexed.values.sort_by { |thread| thread.fetch("thread_id") }
      end

      private

      attr_reader :previous, :observed

      def keep_thread(thread, indexed:, references:)
        id = thread.fetch("thread_id")
        indexed[id] ||= thread if references.include?(id)
      end

      def attach(item, prior:)
        return item unless prior
        revision = prior.fetch("revision")
        item.merge("previous_revision" => item.fetch("revision") == revision ? prior["previous_revision"] : revision)
      end

      def deleted(item)
        return item if item["remote_state"] == "deleted"
        changes = {"feedback_id" => item.fetch("feedback_id"), "previous_revision" => item.fetch("revision"), "remote_state" => "deleted"}
        item.merge(changes).merge("revision" => FeedbackValues.digest(changes), "updated_at" => observed)
      end
    end
  end
end
