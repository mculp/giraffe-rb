# frozen_string_literal: true

module PrGraph
  module GitHub
    module ThreadQueries
      THREAD_QUERY = <<~GRAPHQL.freeze
        query($owner:String!, $name:String!, $number:Int!, $endCursor:String) {
          repository(owner:$owner, name:$name) {
            pullRequest(number:$number) {
              reviewThreads(first:100, after:$endCursor) {
                nodes {
                  id isResolved isOutdated path line
                  comments(first:100) {
                    totalCount
                    nodes {
                      id databaseId body updatedAt
                      commit { oid }
                      originalCommit { oid }
                      replyTo { id }
                      author {
                        login __typename
                        ... on User { id }
                        ... on Bot { id }
                        ... on Organization { id }
                      }
                    }
                  }
                }
                pageInfo { hasNextPage endCursor }
              }
            }
          }
        }
      GRAPHQL

      OPEN_THREADS_QUERY = <<~GRAPHQL.freeze
        query($owner:String!, $name:String!, $number:Int!, $endCursor:String) {
          repository(owner:$owner, name:$name) {
            pullRequest(number:$number) {
              reviewThreads(first:100, after:$endCursor) {
                nodes {
                  id isResolved isOutdated path line
                  comments(first:1) {
                    nodes {
                      id databaseId
                      author {
                        login __typename
                        ... on User { id }
                        ... on Bot { id }
                        ... on Organization { id }
                      }
                    }
                  }
                }
                pageInfo { hasNextPage endCursor }
              }
            }
          }
        }
      GRAPHQL

    end
  end
end
