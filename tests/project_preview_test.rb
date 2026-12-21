# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/tickets/https"
require_relative "../lib/giraffe/tickets/linear"
require_relative "../lib/giraffe/project/preview"

module ProjectPreviewFixtures
  Reply = Giraffe::Tickets::Https::Reply

  class FakeHttp
    attr_reader :posts

    def initialize(reply) = (@reply, @posts = reply, [])

    def post(url, headers:, body:)
      posts << [url, headers, body]
      reply
    end

    private

    attr_reader :reply
  end

  class PagedHttp
    attr_reader :posts

    def initialize(&answer) = (@answer, @posts = answer, [])

    def post(_url, headers: nil, body:)
      doc = JSON.parse(body)
      posts << doc["variables"]
      Reply.new("200", JSON.generate(answer.call(doc["variables"])))
    end

    private

    attr_reader :answer
  end

  private

  def issue(id, milestone:, relations: [], inverse: [])
    {"identifier" => id, "title" => id, "url" => "https://linear.app/x/#{id}",
     "projectMilestone" => milestone && {"id" => milestone},
     "relations" => {"nodes" => relations}, "inverseRelations" => {"nodes" => inverse}}
  end

  def blocks(id) = {"type" => "blocks", "relatedIssue" => {"identifier" => id}}
  def blocked_by(id) = {"type" => "blocks", "issue" => {"identifier" => id}}

  def fetch(issues)
    doc = {"data" => {"project" => {"id" => "p1", "name" => "P", "url" => "u",
                                    "projectMilestones" => {"nodes" => [{"id" => "m1", "name" => "One"}, {"id" => "m2", "name" => "Two"}]},
                                    "issues" => {"nodes" => issues}}}}
    http = FakeHttp.new(Reply.new("200", JSON.generate(doc)))
    [Giraffe::Tickets::LinearProject.new("p1", http: http, env: {"LINEAR_API_KEY" => "k"}).fetch, http]
  end

  def preview(issues) = Giraffe::Project::Preview.build(fetch(issues).first)
end

# Preview structure, missing links, cycle detection, and malformed input tolerance.
class ProjectPreviewTest < Minitest::Test
  include ProjectPreviewFixtures

  def test_membership_and_blockers_are_separate_structures
    project, = fetch([issue("E-1", milestone: "m1", relations: [blocks("E-2")]),
                      issue("E-2", milestone: "m2", inverse: [blocked_by("E-1")]), issue("E-3", milestone: "m1")])
    assert_equal ["E-1", "E-3"], project["milestones"][0]["issue_ids"]
    assert_equal [{"blocker" => "E-1", "blocked" => "E-2"}], project["blockers"]
  end

  def test_milestone_alone_does_not_block
    result = preview([issue("E-1", milestone: "m1"), issue("E-2", milestone: "m1")])
    assert_empty result["blockers"]
    assert result["schedulable"]
  end

  def test_related_relations_are_ignored
    project, = fetch([issue("E-1", milestone: "m1", relations: [{"type" => "related", "relatedIssue" => {"identifier" => "E-2"}}]),
                      issue("E-2", milestone: "m1")])
    assert_empty project["blockers"]
  end

  def test_out_of_project_blocker_is_a_missing_link
    result = preview([issue("E-1", milestone: "m1", inverse: [blocked_by("OTHER-9")])])
    refute result["schedulable"]
    assert_equal ["E-1", "OTHER-9"], result["missing_links"][0].values_at("issue", "reference")
  end

  def test_unresolved_reference_is_a_missing_link
    result = preview([issue("E-1", milestone: "m1", relations: [{"type" => "blocks", "relatedIssue" => nil}])])
    refute result["schedulable"]
    assert_equal "unresolved reference", result["missing_links"][0]["reason"]
  end

  def test_cycle_names_the_issues
    result = preview([issue("E-1", milestone: "m1", relations: [blocks("E-2")]),
                      issue("E-2", milestone: "m2", relations: [blocks("E-3")]),
                      issue("E-3", milestone: "m1", relations: [blocks("E-1")])])
    refute result["schedulable"]
    assert_equal [1, %w[E-1 E-2 E-3]], [result["cycles"].size, result["cycles"][0][0...-1].sort]
  end

  def test_duplicate_blocker_edges_collapse_in_first_seen_order
    ab, ba = {"blocker" => "A", "blocked" => "B"}, {"blocker" => "B", "blocked" => "A"}
    result = Giraffe::Project::Preview.build({"issues" => [{"id" => "A"}, {"id" => "B"}], "blockers" => [ab, ba, ab.dup]})
    assert_equal [ab, ba], result["blockers"]
  end

  def test_preview_never_raises_on_garbage
    assert_empty Giraffe::Project::Preview.build(nil)["issues"]
    assert_empty Giraffe::Project::Preview.build("x")["blockers"]
    refute Giraffe::Project::Preview.build({"issues" => [{"id" => "A"}], "blockers" => [nil, {"blocker" => "A", "blocked" => "A"}]})["schedulable"]
  end
end

# LinearProject GraphQL HTTP requests, pagination, loop protection, and error handling.
class ProjectLinearFetchTest < Minitest::Test
  include ProjectPreviewFixtures

  def test_fetch_errors
    http = FakeHttp.new(Reply.new("500", ""))
    assert_raises(Giraffe::Error) { Giraffe::Tickets::LinearProject.new("p", http: http, env: {"LINEAR_API_KEY" => "k"}).fetch }
    assert_raises(Giraffe::Error) { Giraffe::Tickets::LinearProject.new("p", http: http, env: {}).fetch }
    assert_empty FakeHttp.new(nil).posts
  end

  def test_fetch_posts_once_with_project_id
    _, http = fetch([])
    assert_equal 1, http.posts.size
    assert_equal({"id" => "p1"}, JSON.parse(http.posts[0][2])["variables"])
  end

  def test_fetch_follows_issue_and_relation_pages
    first = issue("E-1", milestone: "m1").merge("relations" => page([], next_cursor: "r1"))
    http = PagedHttp.new { |vars| paged_response(vars, first: first) }
    result = Giraffe::Tickets::LinearProject.new("p1", http: http, env: {"LINEAR_API_KEY" => "k"}).fetch
    assert_equal %w[E-1 E-2], result["issues"].map { |item| item["id"] }
    assert_equal [{"blocker" => "E-1", "blocked" => "E-2"}], result["blockers"]
  end

  def test_fetch_raises_when_pages_never_end
    http = PagedHttp.new { project_doc(page([issue("E-1", milestone: "m1")], next_cursor: "again")) }
    assert_raises(Giraffe::Error) { Giraffe::Tickets::LinearProject.new("p1", http: http, env: {"LINEAR_API_KEY" => "k"}).fetch }
  end

  def test_fetch_raises_when_a_later_page_fails
    calls = 0
    first_body = JSON.generate(project_doc(page([], next_cursor: "c1")))
    http = Object.new.tap { |client| client.define_singleton_method(:post) { |*| (calls += 1) == 1 ? Reply.new("200", first_body) : Reply.new("502", "") } }
    assert_raises(Giraffe::Error) { Giraffe::Tickets::LinearProject.new("p1", http: http, env: {"LINEAR_API_KEY" => "k"}).fetch }
  end

  private

  def page(nodes, next_cursor:)
    {"nodes" => nodes, "pageInfo" => {"hasNextPage" => !next_cursor.nil?, "endCursor" => next_cursor}}
  end

  def project_doc(issues_page, milestones_page: page([{"id" => "m1", "name" => "One"}], next_cursor: nil))
    {"data" => {"project" => {"id" => "p1", "name" => "P", "url" => "u", "projectMilestones" => milestones_page, "issues" => issues_page}}}
  end

  def paged_response(vars, first:)
    return {"data" => {"issue" => {"relations" => page([blocks("E-2")], next_cursor: nil)}}} if vars["a"]
    return project_doc(page([issue("E-2", milestone: "m1")], next_cursor: nil)) if vars["i"] == "c1"
    project_doc(page([first], next_cursor: "c1"))
  end
end
