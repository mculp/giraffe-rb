# frozen_string_literal: true

require "fileutils"
require "json"
require "time"
require_relative "backends"
require_relative "errors"
require_relative "local_store"
require_relative "run_state"
require_relative "store"

module Giraffe
  # Installs a run's last fully synced checkpoint under a clean local destination
  # and marks it as inspected read-only evidence.
  class RunRestore
    def self.call(id, where:, destination:, ticket: nil)
      new(id: id, where: where, destination: destination, ticket: ticket).call
    end

    def self.inspected?(path) = File.file?(LocalStore.sibling(path, ".inspected.json"))

    def self.mark_inspected(path)
      target = LocalStore.sibling(path, ".inspected.json")
      tmp = "#{target}.tmp"
      File.open(tmp, "w", 0o600) { |file| write_marker(file) }
      File.rename(tmp, target)
    end

    def self.write_marker(file)
      file.write(JSON.generate("read_only" => true, "restored_at" => Time.now.utc.iso8601))
      file.flush
      file.fsync
    end

    def initialize(id:, where:, destination:, ticket:)
      @id = id
      @home = Backends::Home.from(**where)
      @destination = File.expand_path(destination)
      @ticket = ticket
    end

    def call
      validate_target!
      remote, rows = load_remote_rows
      path = install_local(remote, rows: rows)
      [path, rows.last]
    end

    private

    attr_reader :id, :home, :destination, :ticket

    def validate_target!
      raise Error, "invalid run ID" unless id.match?(PrGraph::EventLog::UUID)
      raise Error, "restore destination must be empty" if File.exist?(destination) && Dir.children(destination).any?
    end

    def load_remote_rows
      remote = PrGraph::Store.new(backend: Backends.reader(home.settings, run_id: id, ticket: ticket), run_id: id)
      state = remote.latest_checkpoint || raise(Error, "no fully synced checkpoint")
      raise Error, "checkpoint identity mismatch" unless state["run_id"] == id && home.named_by?(state["config"])
      [remote, RunState.restore_rows(state)]
    end

    def install_local(remote, rows:)
      FileUtils.mkdir_p(destination, mode: 0o700)
      path = File.join(destination, "run.jsonl")
      remote.hydrate(path)
      self.class.mark_inspected(path)
      persist_rows(path, rows: rows)
    end

    def persist_rows(path, rows:)
      local = LocalStore.new(path: path, run_id: id)
      rows.each { |row| local.append_state(row) }
      path
    end
  end
end
