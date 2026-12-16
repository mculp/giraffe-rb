# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/backends/temper"

# A failed Temper sync is told apart as a missing context, denied access or an incomplete sync, and never carries a credential.
class SyncFailureTest < Minitest::Test
  class FailingCli
    private attr_reader :message

    def initialize(message) = @message = message
    def call(*) = raise(PrGraph::TemperCli::Error, message)
  end

  class CreateFailingCli
    private attr_reader :message

    def initialize(message) = @message = message

    def call(*args)
      return {"rows" => []} if args.first(2) == %w[resource list]
      raise(PrGraph::TemperCli::Error, message)
    end
  end

  def failure(message)
    backend = Giraffe::Backends::Temper.new(context: "c", run_id: "r", ticket: "T", cli: FailingCli.new(message), backoff: [])
    assert_raises(Giraffe::Backends::Temper::Error) { backend.open! }
  end

  def test_classifies_codes
    assert_equal "missing_context", Giraffe::SyncFailure.classify("context 'acme' not found")
    assert_equal "access_denied", Giraffe::SyncFailure.classify("403 Forbidden")
    assert_equal "incomplete_sync", Giraffe::SyncFailure.classify("connection reset")
  end

  def test_open_raises_coded_redacted_error
    error = failure("access denied Authorization: Bearer abc.def.ghi token=hunter2")
    assert_equal "access_denied", error.code
    refute_match(/hunter2|abc\.def/, error.message)
  end

  CREATE_FAILURES = {
    "access_denied" => "403 Forbidden Authorization: Bearer abc.def.ghi token=hunter2",
    "missing_context" => "context '+acme/missing' not found api_key=sk-secret99999999"
  }.freeze

  def test_create_resource_raises_coded_redacted_error
    CREATE_FAILURES.each do |expected_code, raw|
      assert_create_failure_is_redacted(raw: raw, expected_code: expected_code)
    end
  end

  private def assert_create_failure_is_redacted(raw:, expected_code:)
    backend = Giraffe::Backends::Temper.new(context: "+acme/missing", run_id: "r", ticket: "T", cli: CreateFailingCli.new(raw), backoff: [])
    error = assert_raises(Giraffe::Backends::Temper::Failure) { backend.open! }
    assert_equal expected_code, error.code
    refute_match(/hunter2|abc\.def|sk-secret99999999/, error.message)
  end

  def test_describe_redacts_plain_errors
    described = Giraffe::SyncFailure.describe(RuntimeError.new("boom password=s3cret ghp_abcdefghijkl"))
    assert_equal "incomplete_sync", described["code"]
    refute_match(/s3cret|ghp_abcdefghijkl/, described["error"])
  end

  SENSITIVE_VALUES = [
    "lin_api_1234567890abcdef1234567890abcdef",
    "AIzaSyDummyKey1234567890123456789012345",
    "sk_live_1234567890abcdef1234",
    "rk_live_1234567890abcdef1234",
    "ASIAIOSFODNN7EXAMPLE",
    "bkua_1234567890abcdef1234567890abcdef",
    "-----BEGIN RSA PRIVATE KEY-----"
  ].freeze

  def test_redact_strips_content_scan_credentials
    SENSITIVE_VALUES.each { |secret| assert_credential_redacted(secret) }
  end

  private def assert_credential_redacted(secret)
      described = Giraffe::SyncFailure.describe(RuntimeError.new("403 forbidden for #{secret}"))
      assert_equal "access_denied", described["code"]
      refute_includes described["error"], secret
      assert_includes described["error"], "[REDACTED]"
  end


end
