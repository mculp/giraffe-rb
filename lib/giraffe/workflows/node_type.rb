# frozen_string_literal: true

module Giraffe
  module Workflows
    # What the engine asks of a kind of node, with the answers most kinds give. A type must define kind, label, can and
    # call(gate). Everything it needs to do its work is on the gate: gate.context is a StepContext, and
    # gate.previous is the record its last completed attempt left.
    module NodeType
      # Raise it when a pinned run could not safely continue under the new behavior.
      def version = 1

      # Where the type is listed in the catalog; equal ranks are listed by kind.
      def rank = 100

      # The core stages a node of this type may sit before.
      def placement = Contract::STAGES

      # The keys a node of this type holds besides Validation::COMMON.
      def fields = []

      # Raises Invalid, in words fit for the editor, when the node's own fields are wrong.
      def validate!(_node, validation:) = validation

      # A failure may send the candidate back to BUILD.
      def blocking? = false

      # A failure is recorded and shown, and the run carries on. Never both advisory and blocking.
      def advisory? = false

      # A person decides it, so it holds no claim on the worktree while it waits.
      def person? = false

      # It may be added to a run that has already started.
      def live? = false

      # What a result rests on besides the node's prerequisites and the candidate. It is worked out from the journal
      # alone, because admission asks without a worktree.
      def pin(_node, progress:) = progress && nil
    end
  end
end
