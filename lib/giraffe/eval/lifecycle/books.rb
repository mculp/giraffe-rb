# frozen_string_literal: true

require "fileutils"
require "json"
require "securerandom"
require_relative "purse"
require_relative "summary"

module Giraffe
  module Eval
    module Lifecycle
      # What a live bench has paid for: every trial's row, written to the output directory as the trial ends. A bench that was
      # stopped goes on from there. It runs no graded trial again, and what was spent before counts towards the cap.
      class Books
        STOPPED = {"outcome" => "void", "error" => "the bench stopped during this trial"}.freeze

        def initialize(out_dir, cap:)
          @path, @lock = File.join(out_dir, "rows.jsonl"), Mutex.new
          FileUtils.mkdir_p(out_dir)
          @purse = Purse.new(cap - spent)
        end

        # The trial's row from before, or else from the block, as long as there is money for all the trial may spend.
        def row(seat, allowance:, turn:, &trial)
          graded(seat) || purse.spend(allowance, turn: turn) { record(seat, held: allowance, &trial) } || seat.row.merge("outcome" => "unpaid", "cost_usd" => 0.0)
        end

        def spent = rows.sum(0.0) { |row| row["cost_usd"] }.round(2)

        private

        attr_reader :path, :lock, :purse

        # The last thing written about each trial that was started.
        def rows
          return [] unless File.file?(path)
          File.readlines(path, encoding: Encoding::UTF_8).map { |line| JSON.parse(line) }.to_h { |row| [row["trial"], row] }.values
        end

        def graded(seat) = rows.find { |row| seat.row.all? { |key, value| row[key] == value } && Summary::OUTCOMES.include?(row["outcome"]) }

        # Until its row is there, a trial counts as one that broke and cost all it was allowed.
        def record(seat, held:)
          trial = SecureRandom.uuid
          add(seat.row.merge(STOPPED, "trial" => trial, "cost_usd" => held))
          add(yield.merge("trial" => trial))
        end

        def add(row)
          lock.synchronize { File.write(path, "#{JSON.generate(row)}\n", mode: "a") }
          row
        end
      end
    end
  end
end
