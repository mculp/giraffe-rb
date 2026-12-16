# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "securerandom"
require "tmpdir"
require_relative "../config"
require_relative "../control"
require_relative "../local_store"
require_relative "demo_fixture"
require_relative "projection"

module Giraffe
  module Items
    # Runs the real scripted bin/giraffe demo fixture for joint Giraffe <-> Orca Items verification.
    class Demo
      BIN = File.expand_path("../../../bin/giraffe", __dir__)

      def self.cli(argv)
        sub = argv.first || "prepare"
        dir = extract_dir(argv.drop(1))
        result = sub == "verify" ? new(dir).verify : new(dir).prepare
        puts JSON.pretty_generate(result)
      end

      def self.extract_dir(args)
        idx = args.index("--dir")
        idx ? args[idx + 1] : Dir.mktmpdir("giraffe-orca-items-demo-")
      end

      def initialize(root)
        @root = File.expand_path(root)
      end

      def prepare
        paths = DemoFixture.new(root).build
        started = run_giraffe("start", "DEMO-1", "--config", paths.fetch("config_path"), "--ticket-file", paths.fetch("ticket_path"))
        summary(paths: paths, run_id: started.fetch("run_id"))
      end

      def verify
        info = prepare
        before = {"rev_a_verify" => node_state(project_at(info, revision: info["sha1_failure_revision"]), id: "VERIFY"),
                  "rev_b_approval" => node_state(project_at(info, revision: info["approval_revision"]), id: "w-human-approval"),
                  "guards" => verify_guards(info)}
        verify_report(info: info, before: before, final: approve_and_resume(info))
      end

      private

      attr_reader :root

      def summary(paths:, run_id:)
        run_path = File.join(paths.fetch("runs_dir"), run_id, "run.jsonl")
        rows = LocalStore.read_states(run_path)
        sha1, fail_rev = sha1_failure(rows)
        proj = Projection.new(paths.fetch("runs_dir"), config: Config.load(paths.fetch("config_path"))).call(run_id)
        build_summary(paths: paths, proj: proj, sha1: sha1, fail_rev: fail_rev)
      end

      def build_summary(paths:, proj:, sha1:, fail_rev:)
        decision = proj.fetch("items").find { |i| i["node_id"] == "w-human-approval" }.fetch("decision")
        {"run_id" => proj.fetch("run_id"), "config_path" => paths.fetch("config_path"), "runs_dir" => paths.fetch("runs_dir"),
         "sha1" => sha1, "sha2" => proj.fetch("candidate_sha"), "sha1_failure_revision" => fail_rev,
         "approval_revision" => proj.fetch("revision"), "verification_sha256" => decision.dig("binding", "verification_sha256"),
         "question_id" => decision.fetch("question_id"), "gh_bin_dir" => paths.fetch("gh_bin_dir")}
      end

      def sha1_failure(rows)
        row = rows.find { |r| r.dig("runtime", "verification_feedback", "failures").to_i.positive? }
        raise Error, "expected VERIFY failure revision in demo run" unless row
        [row.dig("runtime", "verification_feedback", "candidate_sha"), row.fetch("revision")]
      end

      def project_at(info, revision:)
        Projection.new(info["runs_dir"]).call(info["run_id"], at_revision: revision)
      end

      def verify_report(info:, before:, final:)
        {"prepared" => info, "final_status" => final.dig("projection", "run_status"),
         "final_publish" => node_state(final.fetch("projection"), id: "PUBLISH")}.merge(before)
      end

      def verify_guards(info)
        config = Config.load(info.fetch("config_path"))
        {"stale_candidate" => refused_code(config, payload: decide_payload(info, overrides: {"expected_candidate_sha" => info.fetch("sha1")})),
         "answer_bypass" => refused_code(config, payload: decide_payload(info, overrides: {"choice" => "answer", "note" => "Approved"}))}
      end

      def refused_code(config, payload:)
        Control.new(config).call(payload)
        "unexpected_accept"
      rescue Control::Refusal => error
        error.message
      end

      def approve_and_resume(info)
        with_gh_path(info.fetch("gh_bin_dir")) do
          Control.new(Config.load(info.fetch("config_path"))).call(decide_payload(info, overrides: {"resume" => true}))
        end
      end

      def decide_payload(info, overrides: {})
        {"action" => "decide_item", "run_id" => info.fetch("run_id"), "node_id" => "w-human-approval",
         "question_id" => info.fetch("question_id"), "expected_revision" => info.fetch("approval_revision"),
         "expected_candidate_sha" => info.fetch("sha2"), "expected_verification_sha256" => info.fetch("verification_sha256"),
         "choice" => "approve", "actor" => "matt", "request_id" => SecureRandom.uuid, "resume" => false}.merge(overrides).compact
      end

      def node_state(proj, id:)
        node = proj.fetch("items").find { |item| item["node_id"] == id }
        node&.slice("status", "status_note", "candidate_sha", "artifact_digest", "attempt_count")
      end

      def with_gh_path(dir)
        old = ENV.fetch("PATH", "")
        ENV["PATH"] = "#{dir}:#{old}"
        yield
      ensure
        ENV["PATH"] = old
      end

      def run_giraffe(*args)
        out, err, status = Open3.capture3(RbConfig.ruby, BIN, *args)
        raise Error, "bin/giraffe #{args.first} failed: #{err}" unless status.success?
        JSON.parse(out)
      end
    end
  end
end
