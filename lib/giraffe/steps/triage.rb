# frozen_string_literal: true

module Giraffe
  module Steps
    # Reads the ticket against the repository itself before the isolated worktree is cut.
    # Model#guarded still guarantees triage never mutates any file in the primary checkout.
    class Triage
      def call(context)
        repo = context.run.config["repo"]
        context.ask("triage", inputs: {}, cwd: repo) { |output| context.put("triage_brief", content: output.merge("ticket" => context.run.state["ticket"])) }
        context.finish
      end
    end
  end
end
