# frozen_string_literal: true

module HarnessConstants
  ROOT = File.expand_path("../..", __dir__)

  NEEDS_A_SANDBOX_OF_THEIR_OWN = %w[
    test_the_line_that_ran_off_a_phone_at_695756d_cannot_reach_a_draft
    test_a_screen_check_gets_the_network_and_little_of_the_home_directory
    test_no_check_can_reach_the_keychain
    test_mktemp_works_in_the_sandbox_when_tmpdir_points_elsewhere
  ].freeze

  MUTATION = "diff --git a/app.rb b/app.rb\n--- a/app.rb\n+++ b/app.rb\n@@ -1 +1 @@\n-def greeting(name); \"Hello \" + name; end\n+def greeting(name); \"hello \" + name; end\n"

  SHA_A, SHA_B = "a" * 40, "b" * 40
end
