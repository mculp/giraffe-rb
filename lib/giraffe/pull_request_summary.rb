# frozen_string_literal: true

require "digest"
require_relative "errors"
require_relative "requested_text"
require_relative "workflows/skipped_inputs"

module Giraffe
  # GitHub hosts the human-authored body. Only the delimited summary is managed by Giraffe.
  module PullRequestSummary
    START = "<!-- giraffe:summary:start -->"
    FINISH = "<!-- giraffe:summary:end -->"
    ITEM = /\A(?<text>.*?) ?<!-- giraffe:item:(?<id>[\w.-]+):(?<digest>\h{8}) -->\s*\z/
    HEAD_SHA = /\bhead `(?<sha>[0-9a-f]{7,40})`/i

    # proof: is an optional, already generated evidence section appended to the written summary inside the markers.
    # extra: is what only this call has to tell the model.
    def self.generate(context, diff:, proof: nil, extra: {})
      inputs = summary_inputs(context, diff: diff).merge(extra)
      requested = RequestedText.new(inputs["verification"])
      context.ask("pr_body", inputs: inputs.merge(requested.inputs)) { |output| [requested.check!(output), wrap([output.fetch("body").strip, proof].compact.join("\n\n"))] }
    end

    def self.summary_inputs(context, diff:)
      verification = Workflows::SkippedInputs.artifact(context, family: "verification", stage: "VERIFY")
      {"diff" => diff}.merge(verification ? {"verification" => verification} : {}).merge("ui_proof_pending" => context.runtime["ui"])
    end

    def self.wrap(text)
      raise InvalidOutput, "The generated summary contains a reserved marker." if marked?(text)
      "#{START}\n#{text.strip}\n#{FINISH}"
    end

    def self.replace(body, summary:)
      return body.empty? ? summary : "#{body}\n\n#{summary}" unless marked?(body)
      start, finish = body.index(START), body.index(FINISH)
      raise Error, "The PR description has incomplete or duplicate Giraffe summary markers." unless valid?(body, start: start, finish: finish)
      body[0...start] + merge(current: body[(start + START.length)...finish], summary: summary) + body[(finish + FINISH.length)..]
    end

    # One Giraffe-owned line, tagged with a stable id and a digest of its text. A line whose text no longer matches its
    # digest was edited by a person, and a refresh leaves it alone.
    def self.item(id, text:)
      clean = text.strip
      "#{clean} <!-- giraffe:item:#{id.to_s.gsub(/[^\w.-]/, '_')}:#{digest(clean)} -->"
    end

    def self.digest(text) = Digest::SHA256.hexdigest(text.strip)[0, 8]
    def self.parse_lines(text) = text.lines.map { |line| line.chomp.then { |raw| [raw, ITEM.match(raw)] } }

    # Refreshes the Giraffe-owned items of the existing region by id. On the same candidate head, edited items survive
    # in place. When the candidate head changes, fresh proof items are never replaced by older edited proof lines; prior
    # human edits are preserved separately with their original head visible.
    def self.merge(current:, summary:)
      old, fresh = parse_lines(current), parse_lines(summary)
      edited, lines = edited_items(old), summary.lines.map(&:chomp)
      old_head, new_head = head_sha(old), head_sha(fresh)
      return merge_new_head(old: old, lines: lines, edited: edited, old_head: old_head) if old_head && new_head && old_head != new_head
      place(lines: lines.map { |line| edited.fetch(ITEM.match(line)&.[](:id), line) }, kept: unreplaced_edits(edited: edited, lines: lines) + extras(old: old, summary: summary))
    end

    def self.merge_new_head(old:, lines:, edited:, old_head:)
      notes = edited.values.map { |line| archived_note(head: old_head, line: line) }
      place(lines: lines, kept: notes + extras(old: old, summary: lines.join("\n")))
    end

    def self.archived_note(head:, line:) = "> Previous note (head `#{head[0, 8]}`): #{ITEM.match(line)[:text]}"

    def self.head_sha(rows)
      entry = rows.find { |_, match| match && match[:id] == "head" }
      entry && HEAD_SHA.match(entry.last[:text])&.[](:sha)
    end

    def self.unreplaced_edits(edited:, lines:)
      ids = lines.filter_map { |line| ITEM.match(line)&.[](:id) }
      edited.reject { |id, _| ids.include?(id) }.values
    end

    def self.edited_items(old) = old.select { |_, match| match && digest(match[:text]) != match[:digest] }.to_h { |text, match| [match[:id], text] }

    # Lines a person added after the first item, other than ones Giraffe is writing anyway.
    def self.extras(old:, summary:)
      first = old.index { |_, match| match }
      return [] unless first
      generated = summary.lines.filter_map { |raw| ITEM.match(raw.chomp)&.[](:text)&.strip }
      old[first..].select { |text, match| !match && !text.strip.empty? && !generated.include?(text.strip) }.map(&:first)
    end

    def self.place(lines:, kept:)
      return lines.join("\n") if kept.empty?
      at = lines.rindex { |line| ITEM.match?(line) } || lines.length - 2
      lines.insert(at + 1, *kept).join("\n")
    end

    def self.valid?(body, start:, finish:) = start && finish && start < finish && body.scan(START).one? && body.scan(FINISH).one?
    def self.marked?(text) = text.include?(START) || text.include?(FINISH)
  end
end
