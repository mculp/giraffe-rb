# frozen_string_literal: true

require "json"
require_relative "../../../scripts/temper_cli"
require_relative "../shapes"
require_relative "kind_map"
require_relative "legacy_activity"
require_relative "../store"
require_relative "../sync_failure"
require_relative "temper_calls"
require_relative "temper_resource"
require_relative "temper_schemas"

module Giraffe
  module Backends
    # Each run lives on one Temper research resource. Records are data artifacts under enforcing kinds.
    class Temper
      Error = PrGraph::Store::Error
      TAG = "giraffe-live-run"

      class Failure < Error
        def self.new(*details)
          message, code = details
          exception(message).tap { |error| error.define_singleton_method(:code) { code } }
        end
      end

      def self.mirror(settings, run_id:, ticket:)
        new(context: settings["context"], run_id: run_id, ticket: ticket, backoff: [], versioned: true)
      end

      def self.reader(settings, run_id:, ticket:, sleeper: nil)
        new(context: settings["context"], run_id: run_id, ticket: ticket, sleeper: sleeper)
      end

      def initialize(context:, run_id:, ticket:, **options)
        @context = context
        @calls = TemperCalls.new(**call_options(options))
        @resource = TemperResource.new(TemperResource::Identity.new(context, run_id, ticket), calls: calls, pin: options.fetch(:versioned, false))
      end

      def open!
        resource.open!
        TemperSchemas.new(calls, context: context, kinds: resource.kinds).declare!
        self
      end

      def commit(kind:, content:, precedence:, correlation:)
        physical = resource.physical_kind(kind)
        calls.with_file(JSON.generate(resource.kinds.encode(kind, content: content))) do |path|
          calls.call("data-artifact", "commit", resource.id, "--kind", physical, "--intent", "member", "--precedence", precedence.to_s,
                     "--content", "@#{path}", "--correlation", correlation).fetch("artifact_id")
        end
      end

      def contents(kind)
        rows = calls.call("data-artifact", "list", resource.id, "--kind", resource.physical_kind(kind))
        rows.map { |row| resource.kinds.decode(kind, content: row.fetch("content")) }
      end

      def holds_run? = !resource.id.nil?
      def to_s = context
      def settings = {"backend" => "temper", "context" => context}

      private

      attr_reader :context, :calls, :resource

      def call_options(options)
        base = options.except(:versioned, :clock)
        clock = options.fetch(:clock, Kernel)
        base.merge(sleeper: base.fetch(:sleeper, nil).then { |given| given.nil? ? clock.method(:sleep) : given })
      end
    end
  end
end
