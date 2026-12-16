# frozen_string_literal: true

require_relative "../workflows/approval"
require_relative "../workflows/edit"

module Giraffe
  # The workflow-edit commands of one run. catalog_nodes and propose_edit only read. confirm_edit
  # commits through Workflows::Edit.confirm!, which takes the coordinator lock (never the harness
  # lock) so a gate can be accepted while Build or Verify runs.
  # Args: [node_type, before] or ["text", sentence]; request_changes: [question_id, note...].
  class Editing
    READS = %w[catalog_nodes propose_edit].freeze
    COMMANDS = (READS + %w[confirm_edit]).freeze
    CHANGES = {"status" => "changes_requested", "publication_blocked" => true}.freeze

    # `decide` records a decision on an approval gate while holding the run's writer lock.
    def initialize(run, options, decide:)
      @run, @decide = run, decide
      @actor, @request_id, @expected_revision = options.values_at(:actor, :request_id, :expected_revision)
    end

    def apply(command, args)
      return request_changes(args) if command == "request_changes"
      return confirm(args) if command == "confirm_edit"
      view = Workflows::Edit.live_view(@run)
      command == "propose_edit" ? propose(view, args) : catalog(view, args)
    end

    # A retried request reaches here without having run apply, so the result is rebuilt. An
    # enforced gate must not be shown as unconfirmed.
    def replay(command, args) = command == "request_changes" ? CHANGES : apply(command, args)

    private

    def payload(args)
      return Workflows::Edit.parse(args.drop(1).join(" ")) if args.first == "text"
      {"node_type" => args[0] || Workflows::Edit::DEFAULT_TYPE, "before" => args[1] || Workflows::Edit::PUBLISH}
    end

    def catalog(view, args)
      {"status" => "catalog", "nodes" => Workflows::Edit.catalog(view, before: payload(args)["before"])}
    end

    def propose(view, args)
      wanted = payload(args)
      proposal = Workflows::Edit.propose(view, node_type: wanted["node_type"], before: wanted["before"], expected_revision: @expected_revision)
      proposal.except("snapshot").merge("display_path" => Workflows::Edit.display_path(proposal))
    end

    def confirm(args)
      wanted = payload(args)
      Workflows::Edit.confirm!(@run, actor: @actor || Workflows::Approval::DEFAULT_ACTOR, request_id: @request_id,
                               node_type: wanted["node_type"], before: wanted["before"], expected_revision: @expected_revision)
    end

    def request_changes(args)
      @decide.call(args.first) { |approval| approval.request_changes!(args.drop(1).join(" ")) }
      CHANGES
    end
  end
end
