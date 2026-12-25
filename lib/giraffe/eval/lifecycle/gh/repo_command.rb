# frozen_string_literal: true

module Giraffe
  module Eval
    module Lifecycle
      module Gh
        # gh repo view: which repository this is.
        class RepoCommand
          VALUES = {"--json" => :json, "-q" => :jq, "--jq" => :jq, "-b" => :branch, "--branch" => :branch}.freeze

          def initialize(state, origin:)
            @repo = RestView.new(state, origin: origin).repository
          end

          def call(argv)
            action, *rest = argv
            raise Unsupported, "repo #{action}" unless action == "view"
            flags = Arguments.parse(rest, values: VALUES)
            flags[:json] ? Output.json(flags.pick(facts), jq: flags[:jq]) : Output.lines("name:\t#{repo['full_name']}", "description:\t")
          end

          private

          attr_reader :repo

          def facts
            owner, name = repo["full_name"].split("/")
            {"id" => repo["node_id"], "name" => name, "nameWithOwner" => repo["full_name"], "owner" => {"login" => owner}, "url" => repo["html_url"],
             "defaultBranchRef" => {"name" => repo["default_branch"]}, "isPrivate" => true, "visibility" => "PRIVATE", "viewerPermission" => "WRITE"}
          end
        end
      end
    end
  end
end
