# frozen_string_literal: true

# Stands in for the claude command: answers each role from a script and logs when every call starts and ends. An entry
# can wait for another role's call to start or end, so a test fixes the order in which two calls finish.
require "json"

class FakeClaude
  DEADLINE = 20

  def initialize(directory, argv:)
    @directory, @argv = directory, argv
  end

  def call
    return puts("2.1.312 (Claude Code)") if argv.include?("--version")
    @prompt = $stdin.read
    log("start")
    answer(entry)
  end

  private

  attr_reader :directory, :argv, :prompt

  def answer(entry)
    wait_for(entry["after"]) if entry["after"]
    sleep entry.fetch("sleep", 0)
    entry.fetch("writes", {}).each { |path, content| write(path, content: content) }
    log("end")
    puts JSON.generate(result(entry))
  end

  def result(entry)
    return {"type" => "result", "subtype" => "error", "is_error" => true, "result" => entry["error"], "total_cost_usd" => 0.1} if entry["error"]
    {"type" => "result", "subtype" => "success", "is_error" => false, "structured_output" => {"output" => entry.fetch("output")}, "total_cost_usd" => 0.1, "num_turns" => 1}
  end

  # The last entry of a role answers every later call to it.
  def entry
    entries = JSON.parse(File.read(File.join(directory, "script.json"))).fetch(role)
    entries.fetch([started(role) - 1, entries.size - 1].min)
  end

  def role
    @role ||= Dir[File.join(__dir__, "../../prompts/*.md")].find { |path| prompt.start_with?(File.read(path)) }.then { |path| File.basename(path, ".md") }
  end

  def write(path, content:)
    require "fileutils"
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
  end

  def wait_for(event)
    deadline = now + DEADLINE
    sleep 0.01 until events.any? { |row| row.values_at("role", "event") == event } || now > deadline
  end

  def log(event)
    File.open(File.join(directory, "calls.jsonl"), "a") { |file| file.syswrite("#{JSON.generate('role' => role, 'event' => event, 'at' => now, 'pid' => Process.pid)}\n") }
  end

  def events = File.readlines(File.join(directory, "calls.jsonl")).map { |line| JSON.parse(line) }
  def started(role) = events.count { |row| row.values_at("role", "event") == [role, "start"] }
  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
end

FakeClaude.new(ARGV.shift, argv: ARGV).call if $PROGRAM_NAME == __FILE__
