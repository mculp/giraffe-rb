# frozen_string_literal: true

module Giraffe
  module Eval
    module Lifecycle
      module Gh
        # What gh prints about a pull request for people.
        class TextView
          PENDING = 8

          def initialize(state, view:)
            @state, @view = state, view
          end

          def pull(comments:)
            row = view.pull
            head = {"title" => row["title"], "state" => row["isDraft"] ? "DRAFT" : row["state"], "author" => row.dig("author", "login"), "number" => row["number"], "url" => row["url"]}
            text = "#{head.map { |name, value| "#{name}:\t#{value}" }.join("\n")}\n--\n#{row['body']}\n"
            comments ? "#{text}#{discussion(row)}" : text
          end

          def checks
            rows = view.checks
            raise Refused, "no checks reported on the '#{state.dig('pull', 'head')}' branch" if rows.empty?
            Output.new(text: rows.map { |row| "#{row.values_at('name', 'bucket').join("\t")}\t#{seconds(row)}\t#{row['link']}\n" }.join, status: status(rows))
          end

          private

          attr_reader :state, :view

          # As gh does, this leaves out the comments on lines of code.
          def discussion(row)
            (row["reviews"] + row["comments"]).map { |said| "--\nauthor:\t#{said.dig('author', 'login')}\n--\n#{said['body']}\n" }.join
          end

          def status(rows)
            buckets = rows.map { |row| row["bucket"] }
            return 1 if buckets.include?("fail")
            buckets.include?("pending") ? PENDING : 0
          end

          def seconds(row)
            return "0" unless row["completedAt"]
            "#{(Time.iso8601(row['completedAt']) - Time.iso8601(row['startedAt'])).round}s"
          end
        end
      end
    end
  end
end
