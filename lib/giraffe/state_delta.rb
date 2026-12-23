# frozen_string_literal: true

require "json"
require_relative "errors"

module Giraffe
  # Lossless recursive hash delta codec for `.state.jsonl` rows.
  # Keeps full snapshots on line 1, periodic keyframes, workflow revisions, and terminal states
  # so journals stay compact while preserving exact per-revision replay and terminal tail reads.
  module StateDelta
    VERSION = 1
    MARKER = "_delta_v"
    KEYFRAME_INTERVAL = 100
    TERMINAL_STATUSES = %w[verified draft_pr delivered planned cancelled failed stopped unconfirmed error].freeze
    ALLOWED_KEYS = %w[_delta_v set patch delete].freeze
    PATCH_KEYS = %w[set patch delete].freeze
    INVALID = "invalid state delta row"

    module_function

    def delta?(value)
      value.is_a?(Hash) && value.key?(MARKER)
    end

    def serialize(content, full_json:, previous:, count:)
      return full_json if full_snapshot?(content, previous: previous, count: count)
      delta = encode(previous, current: content)
      return full_json unless delta
      delta_json = JSON.generate(delta)
      delta_json.bytesize < full_json.bytesize ? delta_json : full_json
    end

    def encode(previous, current:)
      Encoder.encode(previous, current: current)
    end

    def apply(previous, delta:)
      Decoder.apply(previous, delta: delta)
    end

    def apply!(target, delta:)
      Decoder.apply!(target, delta: delta)
    end

    def decode_rows(raw_rows, base: nil)
      current = base
      raw_rows.map { |row| current = delta?(row) ? apply(current, delta: row) : row }
    end

    def decode_lines(text)
      decode_rows(text.each_line.map { |line| JSON.parse(line) })
    end

    def deep_copy(value)
      return value.transform_values { |entry| deep_copy(entry) } if value.is_a?(Hash)
      return value.map { |entry| deep_copy(entry) } if value.is_a?(Array)
      value.is_a?(String) ? value.dup : value
    end

    def full_snapshot?(content, previous:, count:)
      return true if previous.nil? || !content.is_a?(Hash) || content.key?(MARKER)
      return true if content["workflow_revision"] != previous["workflow_revision"]
      TERMINAL_STATUSES.include?(content["status"]) || (count % KEYFRAME_INTERVAL).zero?
    end
    private_class_method :full_snapshot?

    class Encoder
      def self.encode(previous, current:)
        return unless encodable?(previous, current: current)
        new.diff(previous, after: current).merge(MARKER => VERSION)
      end

      def self.encodable?(previous, current:)
        previous.is_a?(Hash) && current.is_a?(Hash) && !current.key?(MARKER) &&
          string_keys?(previous) && string_keys?(current)
      end

      def self.string_keys?(value)
        return true unless value.is_a?(Hash)
        value.all? { |key, entry| key.is_a?(String) && string_keys?(entry) }
      end

      def diff(before, after:)
        set, patch = {}, {}
        deleted = before.keys.reject { |key| after.key?(key) }
        after.each { |key, value| record_change(key, value: value, before: before, targets: [set, patch]) }
        compact(set: set, patch: patch, deleted: deleted)
      end

      private

      def record_change(key, value:, before:, targets:)
        set, patch = targets
        return set[key] = value unless before.key?(key)
        return if before[key].eql?(value)
        store_diff(key, prior: before[key], value: value, targets: targets)
      end

      def store_diff(key, prior:, value:, targets:)
        set, patch = targets
        return set[key] = value unless prior.is_a?(Hash) && value.is_a?(Hash)
        nested = diff(prior, after: value)
        patch[key] = nested unless nested.empty?
      end

      def compact(set:, patch:, deleted:)
        {"set" => set, "patch" => patch, "delete" => deleted}.reject { |_key, value| value.empty? }
      end
    end

    class Decoder
      def self.apply(previous, delta:)
        raise Error, INVALID unless previous.is_a?(Hash) && valid_delta?(delta)
        apply!(StateDelta.deep_copy(previous), delta: delta)
      end

      def self.apply!(target, delta:)
        raise Error, INVALID unless target.is_a?(Hash) && valid_delta?(delta)
        apply_patch(target, patch: delta)
        target
      end

      def self.valid_delta?(delta)
        delta.is_a?(Hash) && delta[MARKER] == VERSION &&
          (delta.keys - ALLOWED_KEYS).empty? && valid_patch?(delta)
      end

      def self.valid_patch?(patch)
        return false unless patch.is_a?(Hash) && (!patch.key?("set") || patch["set"].is_a?(Hash))
        return false if patch.key?("patch") && !patch["patch"].is_a?(Hash)
        !patch.key?("delete") || (patch["delete"].is_a?(Array) && patch["delete"].all?(String))
      end

      def self.apply_patch(target, patch:)
        Array(patch["delete"]).each { |key| target.delete(key) }
        patch["set"]&.each { |key, value| target[key] = StateDelta.deep_copy(value) }
        patch["patch"]&.each { |key, nested| apply_nested(target, key: key, nested: nested) }
      end

      def self.apply_nested(target, key:, nested:)
        child = target[key]
        ok = target.key?(key) && child.is_a?(Hash) && nested.is_a?(Hash) &&
             (nested.keys - PATCH_KEYS).empty? && valid_patch?(nested)
        raise Error, INVALID unless ok
        apply_patch(child, patch: nested)
      end
    end
  end
end
