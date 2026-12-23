# frozen_string_literal: true

require "digest"
require "json"
require_relative "../errors"
require_relative "../mirror_scrub"
require_relative "../store"

module Giraffe
  # Mirrors referenced Workflows::ToolStore blobs from tool_outputs/*.json with
  # pre-scrub digest verification, private-key withholding, scrubbing, and size bounding.
  class MirrorToolOutputs
    TOOL_OUTPUT = PrGraph::Shapes::TOOL_OUTPUT
    MAX_BYTES = PrGraph::ContentScan::MAX_BYTES

    def initialize(store, mirror:)
      @store = store
      @mirror = mirror
    end

    def publish(state)
      return [{}, {}] unless supported?
      items = read_all(state)
      return [{}, {}] if items.empty?
      reconcile_all(items, held: mirror.read_records(TOOL_OUTPUT))
    end

    private

    attr_reader :store, :mirror

    def supported? = mirror.respond_to?(:supports_kind?) ? mirror.supports_kind?(TOOL_OUTPUT) : true

    def reconcile_all(items, held:)
      digests, updated = {}, {}
      items.each { |item| record_item(item, held: held, digests: digests, updated: updated) }
      [digests.sort.to_h, updated]
    end

    def record_item(item, held:, digests:, updated:)
      reconcile_one(item, held: held)
      digests[item[:name]] = item[:sha256]
      updated[item[:ref]] = item[:sha256] if item[:scrubbed]
    end

    def reconcile_one(item, held:)
      matches = held.select { |row| row["name"] == item[:name] }.uniq
      return if matches.one? && same_output?(matches.first, item: item)
      raise Error, "#{mirror.destination} has a different tool output #{item[:name]}" if matches.any?
      mirror.publish_tool_output(item[:name], sha256: item[:sha256], text: item[:text])
    end

    def same_output?(row, item:) = row["sha256"] == item[:sha256] && row["text"] == item[:text]

    def read_all(state) = referenced_digests(state.dig("runtime", "workflow_progress")).filter_map { |ref, shas| load(ref, expected_shas: shas) }

    def referenced_digests(progress)
      return {} unless progress.is_a?(Hash)
      entries = progress.values.flat_map { |row| row.is_a?(Hash) ? [row, *Array(row["history"])] : [] }
      collect_digests(entries)
    end

    def collect_digests(entries)
      entries.each_with_object({}) do |row, map|
        next unless row.is_a?(Hash) && row["outputs_ref"].is_a?(String)
        (map[row["outputs_ref"]] ||= []) << row["outputs_sha256"]
      end.sort.to_h
    end

    def load(ref, expected_shas:)
      name = valid_name(ref)
      path = name && safe_file(File.join(File.dirname(store.path), "tool_outputs"), name: name)
      path && prepare(ref: ref, name: name, raw: File.binread(path), expected_shas: expected_shas)
    rescue SystemCallError, JSON::ParserError, EncodingError
      nil
    end

    def valid_name(ref)
      return nil unless ref.start_with?("tool_outputs/")
      name = ref.delete_prefix("tool_outputs/")
      name if name.match?(PrGraph::Store::TOOL_OUTPUT_NAME)
    end

    def safe_file(dir, name:)
      return nil unless File.directory?(dir) && !File.symlink?(dir)
      path = File.join(dir, name)
      return nil unless File.file?(path) && !File.symlink?(path)
      path if File.realpath(path) == File.join(File.realpath(dir), name)
    end

    def prepare(ref:, name:, raw:, expected_shas:)
      return nil unless digest_matches?(raw, expected_shas: expected_shas)
      utf8 = raw.force_encoding(Encoding::UTF_8)
      return nil unless utf8.valid_encoding?
      build_item(ref: ref, name: name, utf8: utf8, parsed: JSON.parse(utf8))
    end

    def digest_matches?(raw, expected_shas:)
      actual = Digest::SHA256.hexdigest(raw)
      expected_shas.all? { |sha| sha.is_a?(String) && sha == actual }
    end

    def build_item(ref:, name:, utf8:, parsed:)
      return nil if MirrorScrubValues.private_material?(parsed)
      text, changed = scrubbed_json(utf8, parsed: parsed)
      pack_if_fits(ref: ref, name: name, text: text, changed: changed)
    end

    def pack_if_fits(ref:, name:, text:, changed:)
      sha = Digest::SHA256.hexdigest(text)
      fits?(name, sha256: sha, text: text) ? {ref: ref, name: name, sha256: sha, text: text, scrubbed: changed} : nil
    end

    def scrubbed_json(utf8, parsed:)
      scrubbed = MirrorScrubValues.tree(parsed)
      scrubbed == parsed ? [utf8, false] : [JSON.generate(scrubbed), true]
    end

    def fits?(name, sha256:, text:)
      JSON.generate("name" => name, "sha256" => sha256, "text" => text).bytesize <= MAX_BYTES
    end
  end
end
