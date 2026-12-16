# frozen_string_literal: true

require "json"
require_relative "errors"

module Giraffe
  # Parses single or batched answers for `giraffe answer` and formats the concise --summary view.
  class CliAnswer
    FLAG_NAMES = {batch: "--batch", answers: "--answer", summary: "--summary"}.freeze

    def self.flags(opts, options)
      opts.on("--batch SOURCE") { |value| options[:batch] = value }
      opts.on("--answer PAIR") { |value| (options[:answers] ||= []) << value }
      opts.on("--summary") { options[:summary] = true }
    end

    def self.check!(command, options)
      FLAG_NAMES.each { |key, flag| raise Error, "#{flag} requires answer" if options[key] && command != "answer" }
      raise Error, "--batch and --answer cannot be used together" if options[:batch] && options[:answers]
    end

    def initialize(options, stdin: $stdin)
      @options, @stdin = options, stdin
    end

    def call(run, controller, args)
      payload = prepare(args)
      controller.change(run, "answer", payload)
      @options[:summary] ? summary(run, payload) : yield
    end

    def prepare(args)
      return parse_batch(args) if @options[:batch]
      return parse_pairs(args) if @options[:answers]
      args
    end

    def summary(run, payload)
      remaining = run.state.fetch("questions", [])
      {"path" => run.path, "run_id" => run.id, "revision" => run.state["revision"], "status" => run.state["status"],
       "answered" => answered_ids(payload), "remaining_count" => remaining.size,
       "questions" => remaining.map { |q| q.slice("id", "text", "role", "kind") }, "sync" => run.store.sync_status}
    end

    private

    def answered_ids(payload) = payload.first.is_a?(Array) ? payload.map(&:first) : [payload.first].compact

    def parse_pairs(args)
      raise Error, "unexpected positional arguments with --answer" if args.any?
      @options[:answers].map { |entry| split_pair(entry) }
    end

    def split_pair(entry)
      id, text = entry.split("=", 2)
      raise Error, "invalid --answer entry (expected QUESTION_ID=ANSWER)" if text.nil? || id.to_s.strip.empty?
      [id, text]
    end

    def parse_batch(args)
      raise Error, "unexpected positional arguments with --batch" if args.any?
      extract_pairs(unwrap_answers(parse_json(read_source(@options[:batch]))))
    end

    def read_source(source)
      return @stdin.read.to_s if source == "-"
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
      data.map { |id, text| validate_pair(id, text) }
    end

    def extract_array(data)
      raise Error, "batch JSON must contain at least one answer" if data.empty?
      data.map { |entry| entry_pair(entry) }
    end

    def entry_pair(entry)
      return validate_pair(entry["id"] || entry["question_id"], entry["answer"]) if entry.is_a?(Hash)
      return validate_pair(entry[0], entry[1]) if entry.is_a?(Array) && entry.size == 2
      raise Error, "invalid batch entry: expected {id, answer} or [id, answer]"
    end

    def validate_pair(id, text)
      raise Error, "invalid batch entry: question id must be a non-empty string" unless id.is_a?(String) && !id.strip.empty?
      raise Error, "invalid batch entry for #{id}: answer must be a string" unless text.is_a?(String)
      [id, text]
    end
  end
end
