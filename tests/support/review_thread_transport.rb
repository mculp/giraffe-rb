# frozen_string_literal: true

require "json"

# GitHub's answers for one pull request with review threads. Like GitHub, it moves the commit_id of every comment that
# still applies to the current head, and leaves original_commit_id on the commit the reviewer read.
class ReviewThreadTransport
  BOT = {"node_id" => "BOT_1", "login" => "devin-ai-integration[bot]", "type" => "Bot"}.freeze
  HUMAN = {"node_id" => "U_1", "login" => "run-owner", "type" => "User"}.freeze
  AT = "2026-12-20T00:02:00Z"
  Entry = Struct.new(:id, :read_at, :body, :user, :updated_at)
  Thread = Struct.new(:id, :path, :line, :resolved, :outdated, :entries)

  attr_reader :threads, :reviews, :replies

  def initialize(&head)
    @head, @threads, @reviews, @replies = head, [], [], []
  end

  def head = @head.call

  def add_thread(id, body:, **state)
    thread = Thread.new(id, "app.rb", *{line: 12, resolved: false, outdated: false}.merge(state).values, [])
    threads << thread
    say(thread, body: body)
    thread
  end

  # A reply keeps the original commit of the comment that opened the thread.
  def say(thread, body:, user: BOT)
    read_at = thread.entries.empty? ? head : thread.entries.first.read_at
    thread.entries << Entry.new("#{thread.id}-#{thread.entries.length + 1}", read_at, body, user, AT)
  end

  def add_review(body, sha: head)
    reviews << {"node_id" => "PRR_#{reviews.length + 1}", "id" => reviews.length + 1, "body" => body, "user" => BOT,
                "commit_id" => sha, "submitted_at" => AT, "state" => "COMMENTED"}
  end

  # A comment written before there was a head is about the first one that is asked for.
  def capture(*args)
    threads.flat_map(&:entries).each { |entry| entry.read_at ||= head }
    JSON.generate(answer(args.find { |value| value.start_with?("repos/") }, args: args))
  end

  private

  def answer(endpoint, args:)
    return graphql(args) unless endpoint
    return [rows(endpoint)] if endpoint.include?("?")
    return {"node_id" => "PR_12", "number" => 12, "state" => "open", "head" => {"sha" => head}} if endpoint.include?("/pulls/")
    {"node_id" => "R_1"}
  end

  def rows(endpoint)
    return reviews if endpoint.include?("/reviews?")
    return [] if endpoint.include?("/issues/")
    threads.flat_map { |thread| thread.entries.map { |entry| rest_comment(entry, thread: thread) } }
  end

  def rest_comment(entry, thread:)
    {"node_id" => entry.id, "id" => 1, "body" => entry.body, "user" => entry.user, "updated_at" => entry.updated_at,
     "commit_id" => thread.outdated ? entry.read_at : head, "original_commit_id" => entry.read_at}
  end

  def graphql(args)
    id = args.find { |value| value.start_with?("thread=") }&.delete_prefix("thread=")
    return resolve(id) if args.any? { |value| value.include?("resolveReviewThread") }
    return reply(id, body: args.last.delete_prefix("body=")) if id
    [{"data" => {"repository" => {"pullRequest" => {"reviewThreads" => {"nodes" => threads.map { |thread| node(thread) }}}}}}]
  end

  # Resolving a thread again changes nothing, as on GitHub.
  def resolve(id)
    threads.find { |row| row.id == id }.resolved = true
    {"data" => {"resolveReviewThread" => {"thread" => {"id" => id, "isResolved" => true}}}}
  end

  # The reply comes from the account Giraffe runs as. GitHub leaves the thread open.
  def reply(id, body:)
    replies << [id, body]
    entry = say(threads.find { |row| row.id == id }, body: body, user: HUMAN).last
    {"data" => {"addPullRequestReviewThreadReply" => {"comment" => {"id" => entry.id}}}}
  end

  def node(thread)
    rows = thread.entries.map { |entry| comment_node(entry) }
    {"id" => thread.id, "isResolved" => thread.resolved, "isOutdated" => thread.outdated, "path" => thread.path,
     "line" => (thread.line unless thread.outdated), "comments" => {"totalCount" => rows.length, "nodes" => rows}}
  end

  def comment_node(entry)
    author = {"id" => entry.user["node_id"], "login" => entry.user["login"], "__typename" => entry.user["type"]}
    {"id" => entry.id, "body" => entry.body, "updatedAt" => entry.updated_at, "commit" => {"oid" => head}, "originalCommit" => {"oid" => entry.read_at}, "author" => author}
  end
end
