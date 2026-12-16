# frozen_string_literal: true

require "base64"
require "digest"
require "json"
require "time"
require_relative "../../../scripts/seed_contract"
require_relative "files"
require_relative "manifest"
require_relative "invocation"
require_relative "remote_script"

module PrGraph
  class SeedRuntime
    RESULT_MARKER = "PR_GRAPH_SEED_MANIFEST=".freeze
    REMOTE_KEYS = %w[candidate_sha cleanup error observed_at run_id scenarios schema_version status target].freeze

    attr_reader :captured_stderr, :captured_stdout, :contract

    def initialize(contract: SeedContract.new, clock: -> { Time.now.utc }, command_runner: Seed::Invocation.default_runner)
      @contract = contract
      @manifests = Seed::Manifest.new(contract, clock: clock)
      @invoker = Seed::Invocation.new(command_runner)
      @captured_stdout = ""
      @captured_stderr = ""
    end

    def prepare(plan:, script_path:, manifest_path:)
      contract.validate_plan!(plan)
      Seed::Files.new(script_path, manifest: manifest_path).locked do |files|
        prepare_files(files, plan: plan)
      end
    end

    # The two execution paths share the same locked manifest and exact approved script.
    def execute(plan:, script_path:, manifest_path:, **approval)
      request = Seed::Invocation::Approval.new(**approval)
      contract.validate_plan!(plan)
      Seed::Files.new(script_path, manifest: manifest_path).locked do |files|
        execute_files(files, plan: plan, approval: request)
      end
    end

    def render(plan)
      contract.validate_plan!(plan)
      Seed::RemoteScript.render(Base64.strict_encode64(JSON.generate(plan)), readable_plan: JSON.pretty_generate(plan))
    end

    private

    attr_reader :manifests, :invoker

    def prepare_files(files, plan:)
      script = render(plan)
      files.write_script(script)
      manifest = manifests.for_plan(plan, script: script)
      checked_previous(files, manifest: manifest, mismatch: "existing seed manifest belongs to a different approved script") ||
        persist(files, plan: plan, result: manifest.initial)
    end

    def execute_files(files, plan:, approval:)
      @captured_stdout = @captured_stderr = ""
      script = verified_script(files, plan: plan)
      manifest = manifests.for_plan(plan, script: script)
      previous = checked_previous(files, manifest: manifest, mismatch: "seed manifest script hash changed")
      execute_plan(files, manifest: manifest, previous: previous, approval: approval)
    end

    def verified_script(files, plan:)
      expected = render(plan)
      actual = files.read_script
      raise SeedContract::SeedError, "prepared seed script does not match the plan" unless actual == expected
      actual
    end

    def checked_previous(files, manifest:, mismatch:)
      previous = files.read_manifest
      return unless previous
      contract.validate_manifest!(previous, plan: manifest.plan)
      raise SeedContract::SeedError, mismatch unless previous["script_sha256"] == manifest.sha
      previous
    end

    def execute_plan(files, manifest:, previous:, approval:)
      return persist(files, plan: manifest.plan, result: manifest.initial) if manifest.no_op?
      approval.verify!(manifest.sha)
      persist(files, plan: manifest.plan, result: manifest.running(approval.command))
      persist_result(files, manifest: manifest, receipt: run(approval, script: manifest.script), previous: previous)
    end

    def run(approval, script:)
      receipt = invoker.call(approval.command, script: script)
      @captured_stdout, @captured_stderr = receipt.stdout, receipt.stderr
      receipt
    rescue SystemCallError => error
      failed_run(approval, error: error)
    end

    def failed_run(approval, error:)
      @captured_stderr = error.message
      Seed::Invocation::Receipt.new(approval.command, "", error.message, nil, error)
    end

    def persist_result(files, manifest:, receipt:, previous:)
      result = receipt.error ? checked_uncertainty(manifest, receipt: receipt, error: receipt.error) : finish(manifest, receipt: receipt, previous: previous)
      files.write_manifest(result)
      result
    end

    def finish(manifest, receipt:, previous:)
      checked_result(manifest, receipt: receipt, previous: previous)
    rescue ContractError => error
      checked_uncertainty(manifest, receipt: receipt, error: error)
    end

    def checked_uncertainty(manifest, receipt:, error:)
      result = manifest.uncertain(receipt, error: error)
      contract.validate_manifest!(result, plan: manifest.plan)
      result
    end

    def checked_result(manifest, receipt:, previous:)
      result = Seed::Cleanup.new(previous).preserve(manifest.result(receipt))
      contract.validate_manifest!(result, plan: manifest.plan)
      result
    end

    def persist(files, plan:, result:)
      contract.validate_manifest!(result, plan: plan)
      files.write_manifest(result)
      result
    end
  end
end
