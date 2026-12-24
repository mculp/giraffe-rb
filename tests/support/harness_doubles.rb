# frozen_string_literal: true

module HarnessDoubles
  class FakeGitHub
    attr_reader :calls
    def initialize(changes: ->(_) {})
      @calls, @changes = [], changes
    end

    def publish(**args)
      calls << args
      publication(args).tap(&changes)
    end

    private

    attr_reader :changes

    def publication(args)
      {"schema_version" => 1, "action" => "created", "observed_at" => "2026-10-31T12:00:00Z",
       "repository" => {"id" => "repo-1", "name_with_owner" => "example/app"},
       "pull_request" => pull_request(args)}
    end

    def pull_request(args)
      sha = Giraffe::Git.new.head(args.fetch(:worktree))
      {"id" => "pr-1", "number" => 12, "url" => "https://github.com/example/app/pull/12",
       "base_ref" => args[:base], "head_ref" => args[:head], "head_sha" => sha,
       "is_draft" => true, "state" => "open", "updated_at" => "2026-10-31T12:00:00Z"}
    end
  end

  # Passes or fails each run in its queue, and remembers which checkout each ran in.
  class ScriptedChecks
    attr_reader :runs
    def initialize(*exits) = (@exits, @runs = exits, [])
    def run(tree, commands:, **_)
      runs << [tree, File.read(File.join(tree, "app.rb")), commands.first]
      [{"command" => commands.first, "exit_code" => exits.shift, "excerpt" => "ran"}]
    end

    private

    attr_reader :exits
  end

  class CheckoutCommand
    extend Forwardable

    def_delegator :command, :capture
    attr_reader :timeouts

    def initialize(command)
      @command, @timeouts = command, []
    end

    def run!(argv, **options)
      timeouts << options[:timeout] if argv.include?("add")
      command.run!(argv, **options)
    end

    private

    attr_reader :command
  end

  # A GitHub that remembers the pull request it published, and answers when asked again with what a test says changed.
  class RecoveryGitHub
    extend Forwardable

    def_delegator :publisher, :calls
    attr_reader :asked
    attr_accessor :now, :repository_now

    def initialize(publisher: FakeGitHub.new)
      @publisher = publisher
      @asked, @now, @repository_now = [], {}, {}
    end

    def publish(**args) = @published = publisher.publish(**args)

    def reconcile_pr(repo:, pr_number:)
      asked << [repo, pr_number]
      raise now if now.is_a?(Exception)
      published.merge("action" => "reconciled", "repository" => published["repository"].merge(repository_now),
                       "pull_request" => published["pull_request"].merge(now))
    end

    private

    attr_reader :publisher, :published
  end

  class FakeCi
    AT = "2026-10-31T12:00:00Z"

    attr_reader :asked
    attr_accessor :states

    def initialize(states: ["passed"])
      @states, @asked = states, []
    end

    def reconcile(repo:, pr_number:, candidate_sha:, wake_id:)
      state = next_state(candidate_sha)
      {"schema_version" => 1, "observed_at" => AT, "repository_id" => "repo-1", "pull_request_id" => "pr-1", "pr_number" => pr_number,
       "candidate_sha" => candidate_sha, "wake_id" => wake_id, "overall" => state, "authoritative_run_ids" => ["check-run:1"],
       "checks" => [check(candidate_sha, state: state)]}
    end

    private

    def next_state(candidate_sha)
      asked << candidate_sha
      states.length > 1 ? states.shift : states.first
    end

    def check(candidate_sha, state:)
      {"provider" => "github-check", "provider_identity" => "github", "logical_id" => "check:github:ci", "run_id" => "check-run:1",
       "attempt" => 1, "revision" => "a" * 64, "head_sha" => candidate_sha, "state" => state, "terminal" => true,
       "supersedes_run_id" => nil, "started_at" => AT, "completed_at" => AT, "details_url" => "https://example.test/ci"}
    end
  end

  class FakeDescription
    attr_reader :edits
    attr_accessor :title, :body

    def initialize = (@edits = [])

    def seed(title:, body_file:)
      self.title ||= title
      self.body ||= File.read(body_file)
    end

    def read(**) = PrGraph::GitHub::Description::Live.new(title: title, body: body)

    def edit(title: nil, body_file: nil, **target)
      self.title = title if title
      edits << (self.body = File.read(body_file)) if body_file
      {"pr_number" => target.fetch(:pr_number), "edited" => true}
    end
  end

  # Composed GitHub double for post-publication tests.
  class PostGitHub
    extend Forwardable

    def_delegators :recovery, :calls, :asked, :reconcile_pr, :now, :now=, :repository_now, :repository_now=
    def_delegator :ci_double, :reconcile, :reconcile_ci
    def_delegator :ci_double, :asked, :ci_asked
    def_delegator :ci_double, :states, :ci
    def_delegator :ci_double, :states=, :ci=
    def_delegators :description, :edits, :title, :title=, :body, :body=
    attr_reader :description

    def initialize(recovery: RecoveryGitHub.new, ci_double: FakeCi.new, description: FakeDescription.new)
      @recovery, @ci_double, @description = recovery, ci_double, description
    end

    def publish(**args)
      description.seed(**args.slice(:title, :body_file))
      recovery.publish(**args)
    end

    private

    attr_reader :recovery, :ci_double
  end

  # Automated review feedback that is, and stays, clean. It counts replies.
  class CleanFeedback
    attr_reader :replies

    def initialize = @replies = []

    def reconcile(**request)
      {"schema_version" => 1, "author_policy_version" => 1, "baseline_at" => request.fetch(:baseline_at), "observed_at" => "2026-10-31T12:00:00Z",
       "repository_id" => "repo-1", "pull_request_id" => "pr-1", "pr_number" => request.fetch(:pr_number),
       "candidate_sha" => request.fetch(:candidate_sha), "wake_id" => request.fetch(:wake_id),
       "overall" => "clean", "feedback" => [], "threads" => [], "ledger" => []}
    end

    def review_threads(repo:, pr_number:) = []
    def reply_to_feedback(**args) = replies << args
  end

  # A review-app service that counts what it is asked to do. No run in these tests may reach it.
  class CountingReviewApp
    attr_reader :deployments, :seeds
    def initialize = (@deployments, @seeds = [], [])
    def deploy_review_app(**args) = deployments << args
    def seed_review_app(**args) = seeds << args
  end

  # Transport fixtures for the real GitHubFeedback adapter, including its read-after-reply behavior.
  class FeedbackTransport
    AT = "2026-10-31T12:00:00Z"
    BOT = {"node_id" => "bot-1", "type" => "Bot", "login" => "review-bot"}.freeze
    attr_reader :replies

    def initialize(github)
      @github, @replies = github, []
    end

    def capture(*args)
      endpoint = args.find { |value| value.start_with?("repos/") } || "graphql"
      current = github.reconcile_pr(repo: "example/app", pr_number: 12).fetch("pull_request")
      JSON.generate(response(endpoint, args: args, current: current))
    end

    def response(endpoint, args:, current:)
      return post(args) if endpoint == "repos/example/app/issues/12/comments"
      return repository_data(endpoint, current: current) if %w[repos/example/app repos/example/app/pulls/12 graphql].include?(endpoint)
      feedback_data(endpoint, current: current)
    end

    private def repository_data(endpoint, current:)
      return {"node_id" => "repo-1"} if endpoint == "repos/example/app"
      return {"node_id" => "pr-1", "number" => 12, "state" => "open", "head" => {"sha" => current.fetch("head_sha")}} if endpoint.end_with?("/pulls/12")
      [{"data" => {"repository" => {"pullRequest" => {"reviewThreads" => {"nodes" => []}}}}}]
    end

    private def feedback_data(endpoint, current:)
      return [[comment("comment-1", number: 1, body: "Please add a test for uppercase greeting input"), *replies]] if endpoint.include?("/issues/12/comments?")
      return [[review(current)]] if endpoint.include?("/pulls/12/reviews?")
      return [[]] if endpoint.include?("/pulls/12/comments?")
      raise "Unexpected feedback endpoint #{endpoint}"
    end

    def comment(id, number:, body:, user: BOT)
      {"node_id" => id, "id" => number, "body" => body, "user" => user, "updated_at" => AT}
    end

    def review(current)
      @initial_head = initial_head || current.fetch("head_sha")
      comment("review-1", number: 2, body: "Normalize uppercase greeting input").merge("commit_id" => initial_head, "submitted_at" => AT, "state" => "COMMENTED")
    end

    def post(args)
      raise "Expected a reply POST" unless args.include?("POST")
      body = args.find { |argument| argument.start_with?("body=") }.delete_prefix("body=")
      comment("reply-#{replies.length + 1}", number: replies.length + 10, body: body, user: {"node_id" => "writer-1", "type" => "User", "login" => "run-owner"}).tap do |reply|
        replies << reply
      end
    end

    private

    attr_reader :github, :initial_head
  end

  class LateFeedbackTransport
    def initialize(github)
      @transport = FeedbackTransport.new(github)
      @reads = 0
    end

    def capture(*args)
      endpoint = args.find { |value| value.start_with?("repos/") }
      return JSON.generate([[]]) if endpoint&.include?("/reviews?")
      return transport.capture(*args) unless endpoint&.include?("/issues/12/comments?")
      JSON.generate(late_comments)
    end

    private

    attr_reader :transport, :reads

    def late_comments
      @reads = reads + 1
      reads == 1 ? [[]] : [[transport.comment("late-comment", number: 1, body: "Analysis completed.")]]
    end
  end

  # A review-app service that, like the repository's command asked with the same key, answers a repeated key with the
  # deployment it already made. It counts the deployments it made and the times it was asked.
  class KeyedReviewApp
    attr_reader :created, :asked, :keys
    attr_accessor :die_after_creating

    def initialize = (@created, @asked, @keys, @die_after_creating = {}, 0, [], false)

    def deploy_review_app(candidate_sha:, idempotency_key:, **)
      @asked = asked + 1
      keys << idempotency_key
      created[idempotency_key] ||= {"url" => "https://review.example.test/#{created.length + 1}", "candidate_sha" => candidate_sha}
      raise Crash if die_after_creating && asked == 1
      created[idempotency_key]
    end

    def seed_review_app(**) = raise("no seed script is configured")
  end

  class Crash < Exception; end
end
