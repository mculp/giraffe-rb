# frozen_string_literal: true

module Giraffe
  module Eval
    module Lifecycle
      module Gh
        # The state in the shapes of GitHub's GraphQL API, with every field whatever the query names.
        class GraphView
          def initialize(state, head:)
            @state, @head = state, head
          end

          def threads = {"totalCount" => nodes.size, "nodes" => nodes, "pageInfo" => {"hasNextPage" => false, "endCursor" => nil}}

          def thread(row)
            comments = row["comments"].map { |comment| comment(comment, thread: row) }
            {"id" => row["id"], "isResolved" => row["resolved"], "isOutdated" => row["outdated"], "path" => row["path"],
             "line" => (row["line"] unless row["outdated"]), "originalLine" => row["line"],
             "comments" => {"totalCount" => comments.size, "nodes" => comments}}
          end

          def comment(row, thread:)
            first = thread["comments"].first
            {"id" => "PRRC_#{row['id']}", "databaseId" => row["id"], "body" => row["body"], "createdAt" => row["at"], "updatedAt" => row["at"],
             "path" => thread["path"], "commit" => {"oid" => thread["outdated"] ? row["sha"] : head}, "originalCommit" => {"oid" => row["sha"]},
             "replyTo" => ({"id" => "PRRC_#{first['id']}"} unless first["id"] == row["id"]), "author" => author(row["by"])}
          end

          private

          attr_reader :state, :head

          def nodes = @nodes ||= state["threads"].map { |row| thread(row) }

          # GraphQL leaves the "[bot]" off a bot's login. REST does not.
          def author(user) = {"login" => user["login"].delete_suffix("[bot]"), "__typename" => user["type"], "id" => user["node_id"]}
        end
      end
    end
  end
end
