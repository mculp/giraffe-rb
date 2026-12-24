# frozen_string_literal: true

module Giraffe
  module Eval
    module Lifecycle
      module Gh
        # What can be done to the pull request. Each call changes the state it was given.
        class Pull
          NUMBER = 7

          def initialize(state, origin:)
            @state, @origin = state, origin
          end

          # Takes the fields that GitHub's own API takes.
          def create(fields)
            head, base, title = fields.values_at("head", "base", "title")
            raise Refused, "a pull request for branch \"#{head}\" into branch \"#{base}\" already exists:\n#{url}" if state["pull"]
            raise Refused, "Head sha can't be blank, Base sha can't be blank, No commits between #{base} and #{head}" unless origin.head(head)
            raise Refused, "title can't be blank" if title.to_s.strip.empty?
            state["pull"] = {**fields, "body" => fields["body"].to_s, "state" => "open", "created_at" => State.now, "updated_at" => State.now}
          end

          def edit(changes)
            open!.merge!(changes.compact, "updated_at" => State.now)
          end

          def comment(body, by: AUTHOR)
            open!
            entry(body, by: by).tap { |row| state["comments"] << row }
          end

          def review(body, by: AUTHOR, sha: head_sha)
            open!
            entry(body, by: by).merge("sha" => sha).tap { |row| state["reviews"] << row }
          end

          # Opens a thread on one line of the commit the comment was written against.
          def thread(finding, sha:)
            comment = entry(finding.fetch("body"), by: BOT).merge("sha" => sha)
            text = origin.lines(finding.fetch("path"), at: sha)[finding.fetch("line") - 1]
            row = finding.slice("rule", "path", "line").merge("id" => "PRRT_#{comment['id']}", "text" => text, "resolved" => false, "outdated" => false, "comments" => [comment])
            row.tap { state["threads"] << row }
          end

          def reply(thread, body:)
            open!
            entry(body, by: AUTHOR).merge("sha" => thread["comments"].first["sha"]).tap { |row| thread["comments"] << row }
          end

          def threads = state["threads"]
          def find_thread(id) = threads.find { |row| row["id"] == id } || raise(Refused, "Could not resolve to a node with the global id of '#{id}'.")

          # The thread that a review comment's number belongs to.
          def thread_of(comment_id)
            threads.find { |row| row["comments"].any? { |comment| comment["id"] == comment_id.to_i } } || raise(Refused, "Not Found (HTTP 404)")
          end

          def head_sha = origin.head(state.dig("pull", "head"))
          def url = "https://github.com/#{state['repo']}/pull/#{NUMBER}"

          private

          attr_reader :state, :origin

          def open! = state["pull"].tap { |row| raise(Refused, "no pull requests found") unless row }

          def entry(body, by:)
            raise Refused, "Body can't be blank" if body.to_s.strip.empty?
            {"id" => State.serial(state) + 9_000, "body" => body, "by" => by, "at" => State.now}
          end
        end
      end
    end
  end
end
