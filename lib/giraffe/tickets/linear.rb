# frozen_string_literal: true

require "json"
require_relative "../errors"

module Giraffe
  module Tickets
    # One issue from Linear's GraphQL API, found by its identifier. `http` answers post(url, headers:, body:) with
    # something that has code, body and success?, and `env` holds the key.
    class Linear
      ENDPOINT = "https://api.linear.app/graphql"
      QUERY = "query($id: String!) { issue(id: $id) { identifier title description url } }"

      def initialize(identifier, http:, env:)
        @identifier, @http, @env = identifier, http, env
      end

      def fetch
        reply = http.post(ENDPOINT, headers: headers, body: body)
        raise Error, "Linear ticket fetch failed (HTTP #{reply.code})" unless reply.success?
        ticket_from(issue_in(JSON.parse(reply.body)))
      end

      private

      attr_reader :identifier, :http, :env

      def headers = {"Authorization" => key, "Content-Type" => "application/json"}
      def key = env.fetch("LINEAR_API_KEY") { raise Error, "LINEAR_API_KEY is required" }
      def body = JSON.generate("query" => QUERY, "variables" => {"id" => identifier})

      def issue_in(document)
        raise Error, "Linear refused the ticket query" if document["errors"]
        document.dig("data", "issue") || raise(Error, "Linear ticket not found")
      end

      def ticket_from(issue) = {"id" => issue["identifier"], "title" => issue["title"], "description" => issue["description"].to_s, "url" => issue["url"]}
    end

    # One project from Linear: its milestones, its member issues, and only the explicit blocks/blockedBy relations.
    # Milestone membership and blocker edges come back as two separate structures. Related and duplicate
    # relations are ignored. Every connection is paginated with pageInfo { hasNextPage endCursor }; a failed page
    # request or more than PAGE_CAP pages raises so a large project is never silently truncated.
    class LinearProject
      PAGE_CAP = 50
      PAGE = "pageInfo { hasNextPage endCursor }"
      QUERY = <<~GRAPHQL.gsub(/\s+/, " ").strip
        query($id: String!, $m: String, $i: String) { project(id: $id) { id name url
          projectMilestones(first: 50, after: $m) { nodes { id name } #{PAGE} }
          issues(first: 50, after: $i) { nodes { identifier title description url projectMilestone { id }
            relations(first: 50) { nodes { type relatedIssue { identifier } } #{PAGE} }
            inverseRelations(first: 50) { nodes { type issue { identifier } } #{PAGE} } } #{PAGE} } } }
      GRAPHQL
      RELATION_FIELDS = {"relations" => "type relatedIssue { identifier }", "inverseRelations" => "type issue { identifier }"}.freeze

      def initialize(project_id, http:, env:)
        @project_id, @http, @env = project_id, http, env
      end

      def fetch
        project = project_page({})
        milestones = drain(project["projectMilestones"]) { |c| project_page("m" => c)["projectMilestones"] }
        issues = drain(project["issues"]) { |c| project_page("i" => c)["issues"] }
        issues.each { |issue| complete_relations(issue) }
        project_from(project: project, milestones: milestones, issues: issues)
      end

      private

      attr_reader :project_id, :http, :env

      def headers = {"Authorization" => key, "Content-Type" => "application/json"}
      def key = env.fetch("LINEAR_API_KEY") { raise Error, "LINEAR_API_KEY is required" }
      def project_page(cursors) = project_in(post(query: QUERY, variables: {"id" => project_id}.merge(cursors)))

      def post(query:, variables:)
        reply = http.post(Linear::ENDPOINT, headers: headers, body: JSON.generate("query" => query, "variables" => variables))
        raise Error, "Linear project fetch failed (HTTP #{reply.code})" unless reply.success?
        JSON.parse(reply.body)
      end

      def project_in(document)
        raise Error, "Linear refused the project query" if document["errors"]
        document.dig("data", "project") || raise(Error, "Linear project not found")
      end

      def nodes(container) = (container.is_a?(Hash) ? container["nodes"] : nil) || []

      def drain(connection, &next_page)
        all, pages = nodes(connection).dup, 1
        all.concat(nodes(connection = advance_page(connection, pages: pages += 1, &next_page))) while more?(connection)
        all
      end

      def advance_page(connection, pages:)
        raise Error, "Linear project has more than #{PAGE_CAP} pages in one list" if pages > PAGE_CAP
        yield(cursor(connection))
      end

      def more?(connection) = connection.is_a?(Hash) && connection.dig("pageInfo", "hasNextPage") == true
      def cursor(connection) = connection.dig("pageInfo", "endCursor") || raise(Error, "Linear page has no cursor")

      def complete_relations(issue)
        RELATION_FIELDS.each_key do |name|
          issue[name] = {"nodes" => drain(issue[name]) { |c| relation_page(identifier: issue["identifier"], name: name, after: c) }}
        end
      end

      def relation_page(identifier:, name:, after:)
        query = "query($id: String!, $a: String) { issue(id: $id) { #{name}(first: 50, after: $a) { nodes { #{RELATION_FIELDS[name]} } #{PAGE} } } }"
        post(query: query, variables: {"id" => identifier, "a" => after}).dig("data", "issue", name) || raise(Error, "Linear relation page missing")
      end

      def project_from(project:, milestones:, issues:)
        {"project" => project.slice("id", "name", "url"), "milestones" => milestone_rows(milestones: milestones, issues: issues),
         "unassigned_issue_ids" => issues.reject { |i| i.dig("projectMilestone", "id") }.map { |i| i["identifier"] },
         "issues" => issues.map { |i| issue_row(i) }, "blockers" => blockers(issues)}
      end

      def milestone_rows(milestones:, issues:)
        milestones.map { |m| {"id" => m["id"], "name" => m["name"], "issue_ids" => members(issues: issues, milestone_id: m["id"])} }
      end

      def issue_row(issue)
        {"id" => issue["identifier"], "title" => issue["title"], "description" => issue["description"].to_s,
         "url" => issue["url"], "milestone_id" => issue.dig("projectMilestone", "id")}
      end

      def members(issues:, milestone_id:) = issues.select { |i| i.dig("projectMilestone", "id") == milestone_id }.map { |i| i["identifier"] }
      def blockers(issues) = issues.flat_map { |issue| issue_blockers(issue) }.uniq

      def issue_blockers(issue)
        me = issue["identifier"]
        out = nodes(issue["relations"]).select { |r| r["type"] == "blocks" }.map { |r| {"blocker" => me, "blocked" => r.dig("relatedIssue", "identifier")} }
        inn = nodes(issue["inverseRelations"]).select { |r| r["type"] == "blocks" }.map { |r| {"blocker" => r.dig("issue", "identifier"), "blocked" => me} }
        out + inn
      end
    end
  end
end
