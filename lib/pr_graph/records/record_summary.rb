# frozen_string_literal: true

require_relative "record_source"

module PrGraph
  module Records
    class RecordSummary
      REASON_CHARS = 300

      def initialize(source, failures:, attachments:)
        @source, @failures, @attachments = source, failures, attachments
      end

      def body
        lines = header + node_table + red_edges + failure_lines + record_lines
        "#{lines.join("\n")}\n".gsub(ContentScan::SECRET, "[withheld]")
      end

      def metadata
        JSON.generate({"tags" => [RunRecord::TAG], "pr_graph_run" => source.start["run_id"], "ticket" => source.start["ticket"],
                       "status" => source.done? ? "done" : "stopped", "pr" => source.publication&.dig("pr")}.compact)
      end

      private

      attr_reader :source, :failures, :attachments

      def header
        start = source.start
        entry = start["entry"] == "adopt" ? "an existing branch or PR" : "a ticket"
        ["# pr-graph run #{start['ticket']} #{start['run_id']}", "",
         "#{start['ticket']}, entered from #{entry}, #{period}.#{publish_note}"]
      end

      def period
        times = source.events.filter_map { |event| event["ts"] }
        status = source.done? ? "reached DONE" : "stopped before DONE"
        "ran from #{times.first} to #{times.last} and #{status}"
      end

      def publish_note
        publish = source.publication
        " PR #{publish['pr']} at `#{publish['candidate_sha']}`." if publish
      end

      def node_table
        columns = ["", "## Nodes", "", "| Node | Attempts | Last attempt |", "| --- | --- | --- |"]
        attempts = source.events.select { |event| event["e"] == "node" }.group_by { |event| event["attempt_id"] }
        columns + attempts.values.group_by { |rows| rows.first["node"] }.map { |node, rows| node_row(node, attempts: rows) }
      end

      def node_row(node, attempts:)
        closed = attempts.last.any? { |event| event["phase"] == "done" }
        "| #{node} | #{attempts.length} | #{closed ? 'done' : 'open'} |"
      end

      def red_edges
        entries = source.events.filter_map { |edge| "- #{edge['from']} to #{edge['to']}: #{line(edge['reason'])}" if edge["e"] == "edge" }
        ["", "## Red edges", ""] + (entries.empty? ? ["None."] : entries)
      end

      def failure_lines
        entries = findings + stops
        ["", "## Failures", ""] + (entries.empty? ? ["None."] : entries)
      end

      def findings
        failures.filter_map { |row| "- `#{row['failure_id']}` from #{row['source_node']}: #{line(row['reason'])}" if row["e"] == "finding" }
      end

      def stops
        failures.filter_map do |row|
          "- Stopped on `#{row['failure_id']}` after #{row['processed_cycles']} cycles: #{line(row['reason'])}" if row["e"] == "stop"
        end
      end

      def record_lines
        labels = attachments.reject(&:withheld).map(&:label).tally.map { |label, count| count > 1 ? "#{label} (#{count})" : label }
        ["", "## Records", "", "Data artifacts: #{labels.empty? ? 'none' : labels.join(', ')}."] + withheld_lines
      end

      def withheld_lines
        attachments.filter_map { |item| "- Withheld #{item.label} `#{item.key}`: #{item.withheld}." if item.withheld }
      end

      def line(text)
        flat = text.to_s.gsub(/[[:cntrl:][:space:]]+/, " ").strip
        return "[withheld]" if flat.match?(ContentScan::SECRET)

        flat.length > REASON_CHARS ? "#{flat[0, REASON_CHARS]}..." : flat
      end
    end
  end
end
