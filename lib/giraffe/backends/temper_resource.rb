# frozen_string_literal: true

module Giraffe
  module Backends
    class TemperResource
      Identity = Data.define(:context, :run_id, :ticket) do
        def title = "giraffe live run #{ticket} #{run_id}"
      end

      def initialize(identity, calls:, pin:)
        @identity, @calls, @pin = identity, calls, pin
        @kinds = TemperKinds.new
      end

      attr_reader :kinds

      def open!
        @id = find || create
      end

      def id = @id ||= find
      def holds_run? = !id.nil?

      # Locating the resource loads its kind map.
      def physical_kind(kind)
        id
        kinds.physical(kind)
      end

      def holds_kind?(kind)
        id
        kinds.holds?(kind)
      end

      private

      attr_reader :identity, :calls, :pin

      def find
        row = matching_resource
        return unless row
        kinds.load_pin(row.dig("open_meta", "giraffe_kind_map"))
        row.fetch("id")
      end

      def matching_resource
        rows = calls.call("resource", "list", "--context", identity.context, "--type", "research", "--title-contains", identity.run_id,
                          "--all", "--with", "open-meta").fetch("rows")
        matches = rows.select { |row| row.dig("open_meta", "giraffe_run_id") == identity.run_id }
        raise Temper::Error, "multiple live resources claim run #{identity.run_id}; reconcile them before writing" if matches.length > 1
        matches.first
      end

      def create
        kinds.pin_current if pin
        calls.with_file(body) { |path| publish(path) }
      rescue PrGraph::TemperCli::Error => error
        find || raise(creation_failure(error))
      end

      def publish(path)
        calls.once("resource", "create", "--type", "research", "--context", identity.context, "--title", identity.title,
                   "--open-meta", metadata, "--body", "@#{path}").fetch("id")
      end

      def metadata
        JSON.generate({"tags" => [Temper::TAG], "giraffe_run_id" => identity.run_id, "ticket" => identity.ticket, "giraffe_kind_map" => kinds.pin}.compact)
      end

      def body
        "# #{identity.title}\n\nThis run is in progress. Its event, artifact, and failure logs, its " \
          "coordinator manifests, and its artifacts are stored here as data artifacts as the harness writes them.\n"
      end

      def creation_failure(error)
        calls.failure("resource creation was not confirmed: #{SyncFailure.redact(error.message)}; retry sync to reconcile", raw: error.message)
      end
    end
  end
end
