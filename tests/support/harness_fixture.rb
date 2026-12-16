# frozen_string_literal: true

require_relative "harness_test_environment"
require_relative "harness_constants"
require_relative "harness_doubles"
require_relative "harness_sharding"
require_relative "harness_repository_fixture"
require_relative "harness_scenario_fixture"
require_relative "harness_storage_fixture"
require_relative "harness_cli_fixture"
require_relative "harness_workflow_fixture"
require_relative "harness_proof_fixture"
require_relative "harness_refusal_fixture"
require_relative "harness_screens_fixture"
require_relative "harness_publication_fixture"
require_relative "harness_delivery_fixture"
require_relative "harness_build_fixture"
require_relative "harness_recovery_fixture"

module HarnessFixture
  include HarnessRepositoryFixture
  include HarnessScenarioFixture
  include HarnessStorageFixture
  include HarnessCliFixture
  include HarnessWorkflowFixture
  include HarnessProofFixture
  include HarnessRefusalFixture
  include HarnessScreensFixture
  include HarnessPublicationFixture
  include HarnessDeliveryFixture
  include HarnessBuildFixture
  include HarnessRecoveryFixture
end
