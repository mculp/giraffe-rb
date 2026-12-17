# frozen_string_literal: true

require_relative "workflows/adopt_pr"

module Giraffe
  # Persist enough to reopen the run before acknowledging its creation. For a
  # queued run the first mirror sync belongs to the independent writer.
  class RunCreation
    KINDS = %w[project milestone issue].freeze
    TOKEN = /\A[A-Za-z0-9][A-Za-z0-9._:-]{0,127}\z/
    CHILD_KEYS = %w[child_run_id request_id outcome].freeze

    # `hierarchy` holds optional `kind`, `parent_run_id` and `children` for project/milestone/issue runs.
    # A plain single-ticket run passes none of them and its state is unchanged.
    def initialize(config:, ticket:, id:, options: {})
      raise Error, "invalid run ID" unless id.match?(PrGraph::EventLog::UUID)
      Workflows::AdoptPr.validate_start!(config, ticket: ticket)
      @config, @ticket, @id, @deferred = config, ticket, id, options.fetch(:deferred, false)
      @hierarchy = build_hierarchy(options)
      @path = File.join(config["runs_dir"], id, "run.jsonl")
    end

    def create
      FileUtils.mkdir_p(config["runs_dir"], mode: 0o700)
      Dir.mkdir(File.dirname(path), 0o700)
      run = yield(path, state)
      run.save!
      emit_start(run)
    end

    private

    attr_reader :config, :ticket, :id, :deferred, :hierarchy, :path

    def state
      {"version" => 1, "run_id" => id, "session" => "giraffe-#{id}", "revision" => 0,
       "config" => config.data, "ticket" => ticket, "status" => deferred ? "queued" : "running",
       "questions" => [], "answers" => {}, "runtime" => {}, "created_at" => Time.now.utc.iso8601(6), "error" => nil}.merge(hierarchy)
    end

    def build_hierarchy(raw)
      kind, parent_run_id, children = raw.values_at(:kind, :parent_run_id, :children)
      return {} if kind.nil? && parent_run_id.nil? && children.nil?
      kind ||= "issue"
      validate_hierarchy!(kind, parent_run_id: parent_run_id)
      {"kind" => kind, "parent_run_id" => parent_run_id, "children" => normalize_children(children || {})}
    end

    def validate_hierarchy!(kind, parent_run_id:)
      raise Error, "run kind must be #{KINDS.join(', ')}" unless KINDS.include?(kind)
      unless parent_run_id.nil? || (parent_run_id.is_a?(String) && parent_run_id.match?(PrGraph::EventLog::UUID))
        raise Error, "invalid parent run ID"
      end
      raise Error, "a project run has no parent" if kind == "project" && parent_run_id
    end

    def normalize_children(children)
      raise Error, "children must map node IDs to child records" unless children.is_a?(Hash)
      children.to_h { |node, record| [validate_node(node), normalize_child(record)] }
    end

    def validate_node(node)
      key = node.to_s
      raise Error, "invalid child node ID" unless key.match?(TOKEN)
      key
    end

    def normalize_child(record)
      raise Error, "child record must be a hash" unless record.is_a?(Hash)
      row = record.transform_keys(&:to_s)
      raise Error, "unknown child key(s): #{(row.keys - CHILD_KEYS).join(', ')}" if (row.keys - CHILD_KEYS).any?
      {"child_run_id" => validate_child_id(row["child_run_id"]), "request_id" => validate_request_id(row["request_id"]), "outcome" => normalize_outcome(row["outcome"])}
    end

    def validate_child_id(child_id)
      raise Error, "invalid child run ID" unless child_id.is_a?(String) && child_id.match?(PrGraph::EventLog::UUID)
      child_id
    end

    def validate_request_id(request)
      raise Error, "invalid child request ID" unless request.nil? || (request.is_a?(String) && request.match?(TOKEN))
      request
    end

    def normalize_outcome(outcome)
      return nil if outcome.nil?
      list = Array(outcome)
      raise Error, "invalid child outcome" unless list.all? { |name| name.is_a?(String) && name.match?(TOKEN) }
      list.dup
    end

    def entry = Workflows::AdoptPr.adopted?(config["workflow_snapshot"]) ? "adopt" : "ticket"

    def emit_start(run)
      payload = {"e" => "run_start", "entry" => entry, "ticket" => ticket.fetch("id")}
      run.store.event_log.emit(path, run_id: id, session: run.state["session"], payload: payload)
      run
    end
  end
end
