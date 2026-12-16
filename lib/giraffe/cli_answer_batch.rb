# frozen_string_literal: true

require "json"
require_relative "errors"

module Giraffe
  class CliAnswerBatch
    def initialize(stdin)
      @stdin = stdin
    end

    def read(source)
      extract_pairs(unwrap_answers(parse_json(read_source(source))))
    end

    private

    attr_reader :stdin

    def read_source(source)
      return stdin.read.to_s if source == "-"
      return File.read(source) if File.file?(source)
      return source if source.lstrip.start_with?("{", "[")
      raise Error, "batch file not found: #{source}"
    end

    def parse_json(raw)
      JSON.parse(raw)
    rescue JSON::ParserError => error
      raise Error, "invalid batch JSON: #{error.message}"
    end

    def unwrap_answers(data)
      return data unless data.is_a?(Hash) && data.keys == ["answers"]
      wrapped = data["answers"]
      wrapped.is_a?(Hash) || wrapped.is_a?(Array) ? wrapped : data
    end

    def extract_pairs(data)
      return extract_hash(data) if data.is_a?(Hash)
      return extract_array(data) if data.is_a?(Array)
      raise Error, "batch JSON must be an object or array"
    end

    def extract_hash(data)
      raise Error, "batch JSON must contain at least one answer" if data.empty?
      data.map { |id, text| validate_pair(id, text: text) }
    end

    def extract_array(data)
      raise Error, "batch JSON must contain at least one answer" if data.empty?
      data.map { |entry| entry_pair(entry) }
    end

    def entry_pair(entry)
      return named_pair(entry) if entry.is_a?(Hash)
      return validate_pair(entry[0], text: entry[1]) if entry.is_a?(Array) && entry.size == 2
      raise Error, "invalid batch entry: expected {id, answer} or [id, answer]"
    end

    def named_pair(entry)
      id = entry["id"]
      validate_pair(id || entry["question_id"], text: entry["answer"])
    end

    def validate_pair(id, text:)
      raise Error, "invalid batch entry: question id must be a non-empty string" unless id.is_a?(String) && !id.strip.empty?
      raise Error, "invalid batch entry for #{id}: answer must be a string" unless text.is_a?(String)
      [id, text]
    end
  end
end
