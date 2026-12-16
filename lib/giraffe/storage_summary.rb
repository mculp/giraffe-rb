# frozen_string_literal: true

require_relative "sync_failure"
require_relative "backends"

module Giraffe
  # What the panel may say about where a run is stored: the mode, backend, a destination label and a redacted failure
  # code. Raw error text, host paths and credentials never pass through here.
  class StorageSummary
    DESTINATIONS = {"sqlite" => ->(_) { "SQLite database" }}.freeze

    def initialize(raw:, config:)
      @raw = raw || {}
      @config = config || {}
    end

    def to_h
      raw.slice("synced", "revision", "event_seq", "pending_checkpoint")
         .merge("mode" => config["store"], "failed" => !!raw["error"], "backend" => backend, "destination" => destination, "error_code" => code)
    end

    private

    attr_reader :raw, :config

    def local? = config["store"] == "local"
    def backend = local? ? "local" : config.fetch("backend", Backends::DEFAULT)
    def destination = local? ? "This machine" : DESTINATIONS.fetch(config["backend"], ->(cfg) { cfg["context"].to_s }).call(config)

    def code
      return raw["code"] if SyncFailure::CODES.include?(raw["code"])
      "incomplete_sync" if raw["error"]
    end
  end
end
