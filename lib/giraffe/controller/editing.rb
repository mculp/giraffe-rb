# frozen_string_literal: true

require_relative "../workflows/approval"
require_relative "../workflows/edit"

module Giraffe
  # Workflow edits use the coordinator lock so an approval gate can be accepted during Build or Verify.
  class Editing
    READS = %w[catalog_nodes propose_edit].freeze
    COMMANDS = (READS + %w[confirm_edit]).freeze
    CHANGES = {"status" => "changes_requested", "publication_blocked" => true}.freeze

    def initialize(run, authority:, decide:)
      @run, @authority, @decide = run, authority, decide
    end

    def apply(command, args:)
      return request_changes(args) if command == "request_changes"
      return confirm(args) if command == "confirm_edit"
      view = Workflows::Edit.live_view(run)
      command == "propose_edit" ? propose(view, args: args) : catalog(view, args: args)
    end

    # A retried confirmation must reflect the gate now enforced by the workflow.
    def replay(command, args:) = command == "request_changes" ? CHANGES : apply(command, args: args)

    private

    attr_reader :run, :authority, :decide

    def payload(args)
      return Workflows::Edit.parse(args.drop(1).join(" ")) if args.first == "text"
      {"node_type" => args[0] || Workflows::Edit::DEFAULT_TYPE, "before" => args[1] || Workflows::Edit::PUBLISH}
    end

    def catalog(view, args:)
      {"status" => "catalog", "nodes" => Workflows::Edit.catalog(view, before: payload(args)["before"])}
    end

    def propose(view, args:)
      wanted = payload(args)
      proposal = Workflows::Edit.propose(view, node_type: wanted["node_type"], before: wanted["before"], expected_revision: authority.revision)
      proposal.except("snapshot").merge("display_path" => Workflows::Edit.display_path(proposal))
    end

    def confirm(args)
      wanted = payload(args)
      Workflows::Edit.confirm!(run, actor: authority.actor || Workflows::Approval::DEFAULT_ACTOR, request_id: authority.id,
                               node_type: wanted["node_type"], before: wanted["before"], expected_revision: authority.revision)
    end

    def request_changes(args)
      decide.call(args.first) { |approval| approval.request_changes!(args.drop(1).join(" ")) }
      CHANGES
    end
  end
end
