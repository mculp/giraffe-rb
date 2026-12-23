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

      def self.mirror(settings, **run)
        new(context: settings["context"], **run, backoff: [], versioned: true)
      end

      def self.reader(settings, sleeper: Kernel.method(:sleep), **run)
        new(context: settings["context"], **run, sleeper: sleeper)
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
        raise Error, "remote run predates #{kind} storage" unless resource.holds_kind?(kind)
        encoded = JSON.generate(resource.kinds.encode(kind, content: content))
        calls.with_file(encoded) { |path| commit_file(kind, path: path, precedence: precedence, correlation: correlation) }
      end

      def contents(kind)
        return [] unless resource.holds_kind?(kind)
        rows = calls.call("data-artifact", "list", resource.id, "--kind", resource.physical_kind(kind))
        rows.map { |row| resource.kinds.decode(kind, content: row.fetch("content")) }
      end

      def holds_run? = resource.holds_run?
      def supports_kind?(kind) = resource.holds_kind?(kind)
      def to_s = context
      def settings = {"backend" => "temper", "context" => context}

      private

      attr_reader :context, :calls, :resource

      def commit_file(kind, path:, precedence:, correlation:)
        calls.call("data-artifact", "commit", resource.id, "--kind", resource.physical_kind(kind), "--intent", "member",
                   "--precedence", precedence.to_s, "--content", "@#{path}", "--correlation", correlation).fetch("artifact_id")
      end

      def call_options(options)
        clock = options.fetch(:clock, Kernel)
        options.except(:versioned, :clock).merge(sleeper: options.compact.fetch(:sleeper) { clock.method(:sleep) })
      end
    end
  end
end
