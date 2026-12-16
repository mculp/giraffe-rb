# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/tickets/https"
require_relative "../lib/giraffe/tickets/linear"
require_relative "../lib/giraffe/project/preview"

class ProjectPreviewTest < Minitest::Test
  Reply = Giraffe::Tickets::Https::Reply

  class FakeHttp
    attr_reader :posts

    def initialize(reply) = (@reply, @posts = reply, [])

    def post(url, headers:, body:)
      @posts << [url, headers, body]
      @reply
    end
  end

  def issue(id, milestone, relations: [], inverse: [])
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
    result = Giraffe::Tickets::LinearProject.new("p1", http: http, env: {"LINEAR_API_KEY" => "k"}).fetch
    [result, http]
  end

  def preview(issues) = Giraffe::Project::Preview.build(fetch(issues).first)

  def test_membership_and_blockers_are_separate_structures
    project, = fetch([issue("E-1", "m1", relations: [blocks("E-2")]), issue("E-2", "m2", inverse: [blocked_by("E-1")]), issue("E-3", "m1")])
    assert_equal ["E-1", "E-3"], project["milestones"][0]["issue_ids"]
    assert_equal [{"blocker" => "E-1", "blocked" => "E-2"}], project["blockers"]
  end

  def test_milestone_alone_does_not_block
    result = preview([issue("E-1", "m1"), issue("E-2", "m1")])
    assert_empty result["blockers"]
    assert result["schedulable"]
  end

  def test_related_relations_are_ignored
    project, = fetch([issue("E-1", "m1", relations: [{"type" => "related", "relatedIssue" => {"identifier" => "E-2"}}]), issue("E-2", "m1")])
    assert_empty project["blockers"]
  end

  def test_out_of_project_blocker_is_a_missing_link
    result = preview([issue("E-1", "m1", inverse: [blocked_by("OTHER-9")])])
    refute result["schedulable"]
    assert_equal "E-1", result["missing_links"][0]["issue"]
    assert_equal "OTHER-9", result["missing_links"][0]["reference"]
  end

  def test_unresolved_reference_is_a_missing_link
    result = preview([issue("E-1", "m1", relations: [{"type" => "blocks", "relatedIssue" => nil}])])
    refute result["schedulable"]
    assert_equal "unresolved reference", result["missing_links"][0]["reason"]
  end

  def test_cycle_names_the_issues
    result = preview([issue("E-1", "m1", relations: [blocks("E-2")]), issue("E-2", "m2", relations: [blocks("E-3")]), issue("E-3", "m1", relations: [blocks("E-1")])])
    refute result["schedulable"]
    assert_equal 1, result["cycles"].size
    assert_equal %w[E-1 E-2 E-3], result["cycles"][0][0...-1].sort
  end

  def test_preview_never_raises_on_garbage
    assert_empty Giraffe::Project::Preview.build(nil)["issues"]
    assert_empty Giraffe::Project::Preview.build("x")["blockers"]
    result = Giraffe::Project::Preview.build({"issues" => [{"id" => "A"}], "blockers" => [nil, {"blocker" => "A", "blocked" => "A"}]})
    refute result["schedulable"]
  end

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

  class PagedHttp
    attr_reader :posts

    def initialize(&answer) = (@answer, @posts = answer, [])

    def post(_url, headers: nil, body:)
      doc = JSON.parse(body)
      @posts << doc["variables"]
      Reply.new("200", JSON.generate(@answer.call(doc["variables"])))
    end
  end

  def page(nodes, next_cursor) = {"nodes" => nodes, "pageInfo" => {"hasNextPage" => !next_cursor.nil?, "endCursor" => next_cursor}}

  def project_doc(issues_page, milestones_page = page([{"id" => "m1", "name" => "One"}], nil))
    {"data" => {"project" => {"id" => "p1", "name" => "P", "url" => "u", "projectMilestones" => milestones_page, "issues" => issues_page}}}
  end

  def test_fetch_follows_issue_and_relation_pages
    first = issue("E-1", "m1").merge("relations" => page([], "r1"))
    http = PagedHttp.new do |vars|
      if vars["a"] then {"data" => {"issue" => {"relations" => page([blocks("E-2")], nil)}}}
      elsif vars["i"] == "c1" then project_doc(page([issue("E-2", "m1")], nil))
      else project_doc(page([first], "c1"))
      end
    end
    result = Giraffe::Tickets::LinearProject.new("p1", http: http, env: {"LINEAR_API_KEY" => "k"}).fetch
    assert_equal %w[E-1 E-2], result["issues"].map { |i| i["id"] }
    assert_equal [{"blocker" => "E-1", "blocked" => "E-2"}], result["blockers"]
  end

  def test_fetch_raises_when_pages_never_end
    http = PagedHttp.new { project_doc(page([issue("E-1", "m1")], "again")) }
    assert_raises(Giraffe::Error) { Giraffe::Tickets::LinearProject.new("p1", http: http, env: {"LINEAR_API_KEY" => "k"}).fetch }
  end

  def test_fetch_raises_when_a_later_page_fails
    calls = 0
    first_body = JSON.generate(project_doc(page([], "c1")))
    http = Object.new
    http.define_singleton_method(:post) do |*|
      calls += 1
      calls == 1 ? Reply.new("200", first_body) : Reply.new("502", "")
    end
    assert_raises(Giraffe::Error) { Giraffe::Tickets::LinearProject.new("p1", http: http, env: {"LINEAR_API_KEY" => "k"}).fetch }
  end
end
