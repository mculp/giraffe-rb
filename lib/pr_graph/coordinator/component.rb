# frozen_string_literal: true

module PrGraph
  class Coordinator
    module Component
      def initialize(runtime)
        @runtime = runtime
      end

      private

      attr_reader :runtime

      def error!(message)
        raise CoordinatorError, message
      end
    end
  end
end
