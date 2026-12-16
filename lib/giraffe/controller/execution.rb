# frozen_string_literal: true

require_relative "background"
require_relative "../resume_recovery"
require_relative "../workflows/promotion"

module Giraffe
  class Controller
    # Preparing a background resume is part of the request that hands over the next journal revision.
    class Execution
      def initialize(run, authority:, writer:, recovery_options:)
        @run, @authority, @writer, @recovery_options = run, authority, writer, recovery_options
      end

      def start = writer.start(&recovery)
      def resume = writer.resume(&recovery)
      def promote = writer.resume(&method(:promote_workflow!))

      private

      attr_reader :run, :authority, :writer, :recovery_options

      def promote_workflow!
        Workflows::Promotion.promote!(run, actor: authority.actor || Workflows::Approval::DEFAULT_ACTOR,
                                      request_id: authority.id || SecureRandom.uuid)
      end

      def recovery
        recovering = ResumeRecovery.new(run, options: recovery_options)
        recovering.method(:call) if recovering.pending?
      end

      class Foreground
        def initialize(run, revision:)
          @run, @revision = run, revision
        end

        def resume(&) = Harness.new(run).run(expected_revision: revision, &)
        alias_method :start, :resume

        private

        attr_reader :run, :revision
      end

      class Detached
        def initialize(run, revision:)
          @run, @revision = run, revision
        end

        def start(&) = Background.launch_initial(run, revision: prepared_revision(&))
        def resume(&) = Background.launch(run, revision: prepared_revision(&))

        private

        attr_reader :run, :revision

        def prepared_revision
          return revision unless block_given?
          run.lock(expected_revision: revision) { yield }
          run.state.fetch("revision")
        end
      end
    end
  end
end
