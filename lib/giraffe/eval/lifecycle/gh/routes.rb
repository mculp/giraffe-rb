# frozen_string_literal: true

module Giraffe
  module Eval
    module Lifecycle
      module Gh
        # The REST endpoints a pull request's author needs. A list answers an array, which the caller pages.
        class Routes
          N = Pull::NUMBER
          GET = {
            /\A\z/ => ->(api) { api.view.repository },
            %r{\Apulls\z} => ->(api) { api.pulls },
            %r{\Apulls/#{N}\z} => ->(api) { api.view.pull },
            %r{\Apulls/#{N}/files\z} => ->(api) { api.origin.files(api.base, head: api.head) },
            %r{\Apulls/#{N}/commits\z} => ->(api) { api.origin.commits(api.base, head: api.head) },
            %r{\Apulls/#{N}/comments\z} => ->(api) { api.view.review_comments },
            %r{\Apulls/#{N}/reviews\z} => ->(api) { api.view.reviews },
            %r{\Aissues/#{N}/comments\z} => ->(api) { api.view.comments },
            %r{\Acommits/([^/]+)/check-runs\z} => ->(api, ref) { api.check_runs(ref) },
            %r{\Acommits/[^/]+/statuses\z} => ->(_api) { [] },
            %r{\Acommits/[^/]+/status\z} => ->(_api) { {"state" => "pending", "total_count" => 0, "statuses" => []} },
            %r{\Acheck-runs/(\d+)\z} => ->(api, id) { api.job(id) },
            %r{\Aactions/jobs/(\d+)/logs\z} => ->(api, id) { api.log(id) }
          }.freeze
          POST = {
            %r{\Aissues/#{N}/comments\z} => ->(api) { api.view.comment(api.pull.comment(api.fields["body"])) },
            %r{\Apulls/#{N}/reviews\z} => ->(api) { api.view.comment(api.pull.review(api.fields["body"])) },
            %r{\Apulls/#{N}/comments/(\d+)/replies\z} => ->(api, id) { api.reply(id) },
            %r{\Apulls/#{N}/comments\z} => ->(api) { api.reply(api.fields["in_reply_to"]) },
            %r{\Apulls\z} => ->(api) { api.create }
          }.freeze
          PATCH = {%r{\A(?:pulls|issues)/#{N}\z} => ->(api) { api.edit }}.freeze
          ALL = {"GET" => GET, "POST" => POST, "PATCH" => PATCH}.freeze

          attr_reader :view, :origin, :pull, :fields

          def initialize(state, origin:, fields: {})
            @state, @origin, @fields = state, origin, fields
            @view, @pull = RestView.new(state, origin: origin), Pull.new(state, origin: origin)
          end

          def call(verb, path:)
            pattern, action = ALL.fetch(verb, {}).find { |route, _action| route.match?(path) }
            raise Unsupported, "#{verb} #{path}" unless action
            action.call(self, *pattern.match(path).captures)
          end

          def base = state.dig("pull", "base")
          def head = pull.head_sha
          def pulls = wanted? ? [view.pull] : []

          def check_runs(ref)
            rows = view.check_runs(origin.head(ref) || ref)
            {"total_count" => rows.size, "check_runs" => rows}
          end

          def job(id) = view.check_run(find_job(id).last, sha: find_job(id).first)
          def log(id) = find_job(id).last["log"].to_s
          def reply(id) = pull.thread_of(id).then { |thread| view.review_comment(pull.reply(thread, body: fields["body"]), thread: thread) }

          def create
            pull.create("head" => fields["head"].to_s.split(":").last, "base" => fields.fetch("base", "main"), "title" => fields["title"], "body" => fields["body"], "draft" => fields["draft"] == true)
            view.pull
          end

          def edit
            pull.edit(fields.slice("title", "body", "state", "base"))
            view.pull
          end

          private

          attr_reader :state

          def wanted?
            asked, opened = fields["head"].to_s.split(":").last, state["pull"]
            opened && [nil, "", opened["head"]].include?(asked) && [nil, "all", opened["state"]].include?(fields["state"])
          end

          def find_job(id)
            state["commits"].each { |sha, row| row["jobs"].each { |job| return [sha, job] if job["id"] == id.to_i } }
            raise Refused, "Not Found (HTTP 404)"
          end
        end
      end
    end
  end
end
