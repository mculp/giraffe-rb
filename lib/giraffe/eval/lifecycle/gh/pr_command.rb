# frozen_string_literal: true

module Giraffe
  module Eval
    module Lifecycle
      module Gh
        # gh pr: what a pull request's author does with it.
        class PrCommand
          VALUES = {"-R" => :repo, "--repo" => :repo, "-B" => :base, "--base" => :base, "-H" => :head, "--head" => :head, "-t" => :title, "--title" => :title,
                    "-b" => :body, "--body" => :body, "-F" => :body_file, "--body-file" => :body_file, "--json" => :json, "-q" => :jq, "--jq" => :jq,
                    "-i" => :interval, "--interval" => :interval, "-s" => :state, "--state" => :state, "-L" => :count, "--limit" => :count,
                    "-l" => :label, "--label" => :label, "--add-label" => :label, "--add-reviewer" => :people, "--add-assignee" => :people,
                    "-r" => :people, "--reviewer" => :people, "-a" => :people, "--assignee" => :people, "-A" => :people, "--author" => :people}.freeze
          SWITCHES = {"-d" => :draft, "--draft" => :draft, "-c" => :comments, "--comments" => :comments, "--comment" => :comments, "--watch" => :watch, "--fail-fast" => :fast,
                      "--required" => :required, "--undo" => :undo, "--name-only" => :names, "--patch" => :patch, "--edit-last" => :last}.freeze
          ACTIONS = %w[create edit view checks comment ready list diff status review].freeze

          def initialize(state, origin:)
            @state, @origin = state, origin
            @pull = Pull.new(state, origin: origin)
          end

          def call(argv)
            action, *rest = argv
            allowed!(action)
            @flags = Arguments.parse(rest, values: VALUES, switches: SWITCHES)
            this_one!(flags.words.first)
            flags[:json] ? json(action) : public_send(action)
          end

          def create
            head = [flags[:head].to_s.split(":").last, only_branch].compact.first
            pull.create("head" => head, "base" => [flags[:base], "main"].compact.first, "title" => flags[:title], "body" => body, "draft" => flags.on?(:draft))
            said(pull.url)
          end

          def edit
            pull.edit("title" => flags[:title], "body" => body, "base" => flags[:base])
            said(pull.url)
          end

          def comment = said("#{pull.url}#issuecomment-#{pull.comment(body)['id']}")
          def review = said("#{pull.url}#pullrequestreview-#{pull.review(body)['id']}")

          def ready
            pull.edit("draft" => flags.on?(:undo))
            said("#{pull.url} is marked as \"#{flags.on?(:undo) ? 'draft' : 'ready for review'}\"")
          end

          def view = Output.new(text: text_view.pull(comments: flags.on?(:comments)), status: 0)
          def status = view
          def checks = text_view.checks

          def list
            return Output.lines unless state["pull"]
            Output.lines(json_view.pull.values_at("number", "title", "headRefName", "state").join("\t"))
          end

          def diff
            row = json_view.pull
            return Output.lines(*row["files"].map { |file| file["path"] }) if flags.on?(:names)
            Output.new(text: origin.diff(row["baseRefName"], head: row["headRefOid"]), status: 0)
          end

          private

          attr_reader :state, :origin, :pull, :flags

          def allowed!(action)
            raise Refused, "a person merges or closes pull requests here, not their author" if %w[merge close].include?(action)
            raise Unsupported, "pr #{action}" unless ACTIONS.include?(action)
            return if %w[create list].include?(action) || state["pull"]
            raise Refused, "no pull requests found for branch \"#{[only_branch, 'main'].compact.first}\""
          end

          # A number or a link can name another pull request. Those are from before this repository's history starts.
          def this_one!(word)
            number = word.to_s[%r{(?:\A\#?|/pull/)(\d+)\z}, 1] or return
            raise Refused, "Could not resolve to a PullRequest with the number of #{number}." unless number.to_i == Pull::NUMBER
          end

          def said(line) = Output.lines(line)
          def body = flags.text(:body, file: :body_file)
          def json_view = @json_view ||= JsonView.new(state, origin: origin)
          def text_view = TextView.new(state, view: json_view)

          # gh takes the branch of the directory it runs in. Only one branch is ever pushed besides main.
          def only_branch = (origin.branches - ["main"]).last

          def json(action)
            data = {"view" => -> { flags.pick(json_view.pull) }, "list" => -> { state["pull"] ? [flags.pick(json_view.pull)] : [] }, "checks" => -> { json_view.checks.map { |row| flags.pick(row) } }}
            raise Unsupported, "pr #{action} --json" unless data.key?(action)
            Output.json(data.fetch(action).call, jq: flags[:jq])
          end
        end
      end
    end
  end
end
