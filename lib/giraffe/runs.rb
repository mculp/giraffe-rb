# frozen_string_literal: true

require "json"
require_relative "config"
require_relative "observer"
require_relative "runs/row"
require_relative "runs/table"

module Giraffe
  # Read-only listing of local runs for the CLI. Never creates the runs directory.
  class Runs
    DEFAULT_LIMIT = 20

    def self.run_cli(options, out: $stdout)
      listing = new(options).call
      out.puts(options[:json] ? JSON.pretty_generate(listing.json) : Table.new(listing).to_s)
      exit 0
    end

    Listing = Data.define(:runs_dir, :rows, :skipped) do
      def json
        body = {ok: true, runs_dir: runs_dir, runs: rows.map(&:to_h)}
        skipped.positive? ? body.merge(skipped: skipped) : body
      end
    end

    def initialize(options)
      @options = options
    end

    def call
      observer = Observer.new(runs_dir).scanned
      catalog = observer.read
      rows = catalog.fetch("runs").first(options.fetch(:limit, DEFAULT_LIMIT)).map { |row| Row.build(row, observer: observer) }
      Listing.new(runs_dir: runs_dir, rows: rows, skipped: catalog.fetch("skipped"))
    end

    private

    attr_reader :options

    def runs_dir
      @runs_dir ||= if options[:runs_dir] then File.expand_path(options[:runs_dir])
                    elsif options[:config] then Config.load(options[:config])["runs_dir"]
                    else File.expand_path(".giraffe/runs", Dir.pwd)
                    end
    end
  end
end
