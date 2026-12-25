# frozen_string_literal: true

module Giraffe
  module Eval
    module Lifecycle
      module Gh
        # Answers the GraphQL calls that work with review threads. It looks for the one thing a call is about, and does not
        # parse the query.
        class GraphQL
          THREAD_ID = /PRRT_\d+/
          BODY = /body:\s*"((?:\\.|[^"\\])*)"/m

          def initialize(state, origin:)
            @state = state
            @pull = Pull.new(state, origin: origin)
          end

          def call(query, variables:)
            return mutate(query, variables: variables) if query.match?(/\A\s*mutation\b/)
            raise Unsupported, "this GraphQL query" unless query.include?("reviewThreads")
            {"data" => {"repository" => {"pullRequest" => {"id" => "PR_7", "number" => Pull::NUMBER, "reviewThreads" => view.threads}}}}
          end

          private

          attr_reader :state, :pull

          def view = GraphView.new(state, head: pull.head_sha)

          def mutate(query, variables:)
            name = query[/\b(addPullRequestReviewThreadReply|resolveReviewThread|unresolveReviewThread)\b/] or raise Unsupported, "this GraphQL mutation"
            thread = pull.find_thread([*variables.values, query].grep(String).filter_map { |text| text[THREAD_ID] }.first)
            {"data" => {name => name == "addPullRequestReviewThreadReply" ? reply(thread, body: body(query, variables: variables)) : resolve(thread, to: name == "resolveReviewThread")}}
          end

          def body(query, variables:)
            inline = query[BODY, 1]
            variables.fetch("body") { inline ? JSON.parse("\"#{inline}\"") : variables.values.grep_v(THREAD_ID).last }
          end

          def reply(thread, body:)
            {"comment" => view.comment(pull.reply(thread, body: body), thread: thread)}
          end

          def resolve(thread, to:)
            thread["resolved"] = to
            {"thread" => view.thread(thread)}
          end
        end
      end
    end
  end
end
