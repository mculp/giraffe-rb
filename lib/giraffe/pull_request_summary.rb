# frozen_string_literal: true

require "digest"
require_relative "errors"

module Giraffe
  # GitHub hosts the human-authored body. Only the delimited summary is managed by Giraffe.
  module PullRequestSummary
    START = "<!-- giraffe:summary:start -->"
    FINISH = "<!-- giraffe:summary:end -->"

    # proof: is an optional, already generated evidence section appended to the written summary inside the markers.
    def self.generate(context, diff, proof: nil, tool_outputs: nil)
      inputs = {"diff" => diff, "verification" => context.artifact("verification"), "ui_proof_pending" => context.runtime["ui"]}
      inputs = inputs.merge("tool_outputs" => tool_outputs) if tool_outputs && !tool_outputs.empty?
      context.ask("pr_body", inputs) { |output| [output, wrap([output.fetch("body").strip, proof].compact.join("\n\n"))] }
    end

    def self.wrap(text)
      raise InvalidOutput, "The generated summary contains a reserved marker." if marked?(text)
      "#{START}\n#{text.strip}\n#{FINISH}"
    end

    def self.replace(body, summary)
      return body.empty? ? summary : "#{body}\n\n#{summary}" unless marked?(body)
      start, finish = body.index(START), body.index(FINISH)
      raise Error, "The PR description has incomplete or duplicate Giraffe summary markers." unless valid?(body, start, finish)
      body[0...start] + merge(body[(start + START.length)...finish], summary) + body[(finish + FINISH.length)..]
    end

    # One Giraffe-owned line, tagged with a stable id and a digest of its text. A line whose text no longer matches its
    # digest was edited by a person, and a refresh leaves it alone.
    def self.item(id, text)
      text = text.strip
      "#{text} <!-- giraffe:item:#{id.to_s.gsub(/[^\w.-]/, '_')}:#{digest(text)} -->"
    end

    ITEM = /\A(?<text>.*?) ?<!-- giraffe:item:(?<id>[\w.-]+):(?<digest>\h{8}) -->\s*\z/

    def self.digest(text) = Digest::SHA256.hexdigest(text.strip)[0, 8]

    # Refreshes the Giraffe-owned items of the existing region by id. Edited items and lines a person added after the
    # first item are kept. Text before the first item is the generated prose and is refreshed with it. A line whose
    # marker a person deleted is theirs to keep, unless its text is exactly a line Giraffe is writing anyway, which would
    # only duplicate it.
    def self.merge(current, summary)
      old = current.lines.map { |line| line.chomp.then { |text| [text, ITEM.match(text)] } }
      edited, lines = edited_items(old), summary.lines.map(&:chomp)
      kept = unreplaced_edits(edited, lines) + extras(old, summary)
      place(lines.map { |line| edited.fetch(ITEM.match(line)&.[](:id), line) }, kept)
    end

    def self.unreplaced_edits(edited, lines)
      ids = lines.filter_map { |line| ITEM.match(line)&.[](:id) }
      edited.reject { |id, _| ids.include?(id) }.values
    end

    def self.edited_items(old) = old.select { |_, m| m && digest(m[:text]) != m[:digest] }.to_h { |text, m| [m[:id], text] }

    # Lines a person added after the first item, other than ones Giraffe is writing anyway.
    def self.extras(old, summary)
      first = old.index { |_, m| m }
      return [] unless first
      generated = summary.lines.filter_map { |raw| ITEM.match(raw.chomp)&.[](:text)&.strip }
      old[first..].select { |text, m| !m && !text.strip.empty? && !generated.include?(text.strip) }.map(&:first)
    end

    def self.place(lines, kept)
      return lines.join("\n") if kept.empty?
      at = lines.rindex { |line| ITEM.match?(line) } || lines.length - 2
      lines.insert(at + 1, *kept).join("\n")
    end

    def self.valid?(body, start, finish) = start && finish && start < finish && body.scan(START).one? && body.scan(FINISH).one?
    def self.marked?(text) = text.include?(START) || text.include?(FINISH)
  end
end
