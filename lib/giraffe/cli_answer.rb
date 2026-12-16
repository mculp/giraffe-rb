# frozen_string_literal: true

require_relative "cli_answer_batch"
require_relative "errors"

module Giraffe
  # Parses single or batched answers for `giraffe answer` and formats the concise --summary view.
  class CliAnswer
    FLAG_NAMES = {batch: "--batch", answers: "--answer", summary: "--summary"}.freeze

    def self.flags(opts, options:)
      opts.on("--batch SOURCE") { |value| options[:batch] = value }
      opts.on("--answer PAIR") { |value| (options[:answers] ||= []) << value }
      opts.on("--summary") { options[:summary] = true }
    end

    def self.check!(command, options:)
      FLAG_NAMES.each { |key, flag| raise Error, "#{flag} requires answer" if options[key] && command != "answer" }
      raise Error, "--batch and --answer cannot be used together" if options[:batch] && options[:answers]
    end

    def initialize(options, stdin: $stdin)
      @options, @stdin = options, stdin
    end

    def call(run, controller:, args:)
      payload = prepare(args)
      controller.change(run, command: "answer", args: payload)
      options[:summary] ? summary(run, payload: payload) : yield
    end

    private

    attr_reader :options, :stdin

    def prepare(args)
      return parse_batch(args) if options[:batch]
      return parse_pairs(args) if options[:answers]
      args
    end

    def summary(run, payload:)
      remaining = run.state.fetch("questions", [])
      {"path" => run.path, "run_id" => run.id, "revision" => run.state["revision"], "status" => run.state["status"],
       "answered" => answered_ids(payload), "remaining_count" => remaining.size,
       "questions" => remaining.map { |q| q.slice("id", "text", "role", "kind") }, "sync" => run.store.sync_status}
    end

    def answered_ids(payload) = payload.first.is_a?(Array) ? payload.map(&:first) : [payload.first].compact

    def parse_pairs(args)
      raise Error, "unexpected positional arguments with --answer" if args.any?
      options[:answers].map { |entry| split_pair(entry) }
    end

    def split_pair(entry)
      id, text = entry.split("=", 2)
      raise Error, "invalid --answer entry (expected QUESTION_ID=ANSWER)" if text.nil? || id.to_s.strip.empty?
      [id, text]
    end

    def parse_batch(args)
      raise Error, "unexpected positional arguments with --batch" if args.any?
      CliAnswerBatch.new(stdin).read(options.fetch(:batch))
    end

  end
end
