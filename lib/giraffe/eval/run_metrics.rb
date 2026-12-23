# frozen_string_literal: true

require_relative "../call_ledger"
require_relative "../observer"
require_relative "../run"

module Giraffe
  module Eval
    # A finished or abandoned run's numbers, read from its journal. Status and spend are the Observer's run
    # snapshot, which splits settled from reserved with CostSplit.
    class RunMetrics
      def self.find(runs_dir)
        path = Dir[File.join(runs_dir, "*", "run.jsonl")].first
        new(runs_dir, path: path) if path
      end

      def initialize(runs_dir, path:)
        @runs_dir, @path = runs_dir, path
      end

      def directory = File.dirname(path)
      def worktree = File.join(directory, "worktree")
      def journal = path

      def to_h
        snapshot.merge(model_calls: paid.size, refusals: refusals, verify_attempts: verify_attempts, error: run.state["error"])
      end

      private

      attr_reader :runs_dir, :path

      def run = @run ||= Run.load(path)

      def snapshot
        data = Observer.new(runs_dir).read(run.id).fetch("run")
        {status: data.fetch("status"), settled_usd: data.fetch("settled_usd"), reserved_usd: data.fetch("reserved_usd")}
      end

      def entries = @entries ||= CallLedger.new(run).entries.values
      def paid = entries.select { |entry| entry.key?("charge") }
      # A refused answer is either still kept as refused, or was asked for again.
      def refusals = entries.count { |entry| entry.key?("refused") || entry.key?("retry_of") }
      def verify_attempts = run.coordinator.snapshot.fetch("attempts").values.count { |attempt| attempt["node"] == "VERIFY" }
    end
  end
end
