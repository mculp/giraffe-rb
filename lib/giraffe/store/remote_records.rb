# frozen_string_literal: true

module PrGraph
  class StoreRecords
    attr_reader :run_id

    def initialize(backend:, run_id:)
      @backend = backend
      @run_id = run_id
    end

    def open! = backend.open!
    def contents(kind) = backend.contents(kind)
    def supports_kind?(kind) = backend.respond_to?(:supports_kind?) ? backend.supports_kind?(kind) : true
    def to_s = backend.to_s

    def commit(kind:, content:, precedence:, correlation:)
      reason = ContentScan.violation(content, JSON.generate(content))
      raise Store::Error, "#{kind} was not stored: #{reason}" if reason
      backend.commit(kind: kind, content: content, precedence: precedence, correlation: correlation)
    end

    Evidence = Data.define(:record, :bytes)

    def commit_evidence(*args)
      evidence = Evidence.new(*args)
      row = evidence.record
      commit(kind: Shapes.family_kind(row.fetch("family")), content: {"record" => row, "content" => utf8(evidence)},
             precedence: row.fetch("seq"), correlation: row.fetch("attempt_id"))
    end

    Manifest = Data.define(:name, :text)

    def commit_manifest(*args)
      manifest = Manifest.new(*args)
      commit(kind: Store::MANIFEST, content: manifest.to_h.transform_keys(&:to_s), precedence: 0,
             correlation: manifest.name[Store::MANIFEST_NAME, :attempt] || run_id)
    end

    def commit_tool_output(name, sha256:, text:)
      content = {"name" => name, "sha256" => sha256, "text" => text}
      commit(kind: Store::TOOL_OUTPUT, content: content, precedence: 0, correlation: name.delete_suffix(".json"))
    end

    def commit_call(seq, digest:, entry:)
      commit(kind: Store::CALL_LOG, content: {"seq" => seq, "digest" => digest, "entry" => entry}, precedence: seq, correlation: run_id)
    end

    def read_records(kind)
      raise Store::Error, "#{backend} holds no run #{run_id}" unless backend.holds_run?
      contents(kind)
    end

    def latest_checkpoint
      read_records(Shapes::HARNESS).each_with_index.max_by { |row, index| checkpoint_rank(row, index: index) }&.first
    end

    def checkpoint_rank(row, index:)
      cp = row.dig("runtime", "sync_checkpoint")
      enriched = cp.is_a?(Hash) && (cp.key?("tool_outputs") || cp.key?("calls")) ? 1 : 0
      [row.fetch("revision"), enriched, index]
    end

    def evidence
      Shapes.family_kinds.flat_map { |kind| contents(kind) }.to_h do |content|
        [content.dig("record", "artifact_id"), content.fetch("content")]
      end
    end

    private

    attr_reader :backend

    def utf8(evidence)
      text = evidence.bytes.dup.force_encoding(Encoding::UTF_8)
      raise Store::Error, "artifact #{evidence.record['artifact_id']} content is not UTF-8 text, which the store holds" unless text.valid_encoding?
      text
    end
  end
end
