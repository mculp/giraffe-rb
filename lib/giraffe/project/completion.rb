# frozen_string_literal: true

module Giraffe
  module Project
    # Marks a project delivered. A tick can spend a while asking GitHub about its issues, and the operator may cancel
    # meanwhile, so the latest state is checked under the lock that a cancellation is recorded under.
    module Completion
      def self.record(project)
        project.lock do
          project.check_cancelled!
          project.update(status: "delivered") unless project.state["status"] == "delivered"
        end
      end
    end
  end
end
