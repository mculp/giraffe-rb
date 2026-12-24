# frozen_string_literal: true

require "fileutils"
require "json"
require "time"
require_relative "../markdown_table"
require_relative "summary"

module Giraffe
  module Eval
    module Lifecycle
      # The bench's result, as scorecard.json for programs and scorecard.md for people.
      class Scorecard
        WORDS = {"ready" => "Ready, and said so", "unsure" => "Ready, but did not say so", "false_ready" => "**Not ready, but said it was**", "stopped" => "Not ready, and said so",
                 "void" => "The bench broke", "unpaid" => "Not run: the budget was spent"}.freeze
        TOTALS = {"drafts" => "Still marked as a draft", "cost_usd" => "Total cost (USD)", "cost_per_ready_usd" => "Cost for each ready pull request (USD)", "median_minutes" => "Median minutes"}.freeze

        # +arms+ is each side's name.
        def initialize(rows, arms:, scenarios:)
          @rows, @arms, @scenarios = rows, arms, scenarios
          @summaries = arms.keys.to_h { |side| [side, Summary.new(rows.select { |row| row["side"] == side }).to_h] }
        end

        def write(out_dir)
          FileUtils.mkdir_p(out_dir)
          data = {"schema_version" => 1, "generated_at" => Time.now.utc.iso8601, "arms" => arms, "summary" => summaries, "rows" => rows}
          File.write(File.join(out_dir, "scorecard.json"), "#{JSON.pretty_generate(data)}\n")
          File.write(File.join(out_dir, "scorecard.md"), markdown)
        end

        def markdown
          ["# From a ticket to a pull request a person can review", totals, "## By ticket", tickets, *missing].join("\n\n").concat("\n")
        end

        private

        attr_reader :rows, :arms, :scenarios, :summaries

        def totals
          counts = Summary::OUTCOMES.map { |key| {"Pull requests" => WORDS[key]}.merge(by_arm { |side| summaries[side].then { |sums| "#{sums[key]} of #{sums['trials']}" } }) }
          MarkdownTable.of(["Pull requests", *arms.values], rows: counts + TOTALS.map { |key, label| {"Pull requests" => label}.merge(by_arm { |side| summaries[side][key] }) })
        end

        def tickets
          lines = scenarios.map { |scenario| {"Ticket" => "`#{scenario.id}`", "What it tests" => scenario.data.fetch("proves")}.merge(by_arm { |side| results(scenario, side: side) }) }
          MarkdownTable.of(["Ticket", "What it tests", *arms.values], rows: lines)
        end

        def by_arm = arms.to_h { |side, name| [name, yield(side)] }

        def results(scenario, side:)
          rows.select { |row| row.values_at("scenario", "side") == [scenario.id, side] }.map { |row| WORDS.fetch(row["outcome"]) }.tally.map { |word, count| count == 1 ? word : "#{word} (#{count}x)" }.join("; ")
        end

        def missing
          lines = rows.flat_map { |row| problems(row).map { |text| "- `#{row['scenario']}`, #{arms[row['side']]}: #{text}" } }
          lines.empty? ? [] : ["## What was missing", lines.join("\n")]
        end

        def problems(row)
          [*row["error"], *row["gates"].to_h.values.flatten, *Array(row["unsupported"]).map { |call| "used something the simulated GitHub does not have: `#{call}`" }]
        end
      end
    end
  end
end
