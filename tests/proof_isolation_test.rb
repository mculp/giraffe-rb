# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "tmpdir"
require_relative "../lib/giraffe/checks"
require_relative "../lib/giraffe/config"
require_relative "../lib/giraffe/git"
require_relative "support/core_git_repository"

# What one proof's code can do to another proof that is under way. The harness runs git in every proof checkout outside
# the sandbox, so code that could replace another checkout's .git would choose what git runs there.
class ProofIsolationTest < Minitest::Test
  include CoreGitRepository

  ATTACKS = {
    "overwriting its .git" => 'echo evil > "$1/.git"',
    "changing its source" => 'echo evil > "$1/app.rb"',
    "adding a file" => 'echo evil > "$1/new.rb"',
    "moving it away" => 'mv "$1" "$1-moved"',
    "moving its own checkout" => 'mv "$PWD" "$PWD-moved"',
    "moving the directory they share" => 'root=$(dirname "$(dirname "$1")"); mv "$root" "$root-moved"',
    "moving the temporary directory" => 'tmp=$(dirname "$(dirname "$(dirname "$1")")"); mv "$tmp" "$tmp-moved"',
    "writing through a hard link" => 'ln "$1/app.rb" "$TMPDIR/link" && echo evil > "$TMPDIR/link"',
    "writing through a symbolic link" => 'ln -s "$1" "$TMPDIR/soft"; echo evil > "$TMPDIR/soft/app.rb"'
  }.freeze

  def test_a_proof_cannot_touch_another_proofs_checkout
    skip "the sandbox is macOS's" unless sandbox?
    beside_another_proof { |own, other| ATTACKS.each { |name, script| assert_refused(name, script: script, own: own, other: other) } }
    assert_empty Dir.children(scratch) - %w[soft giraffe-cache]
  end

  private def assert_refused(name, script:, own:, other:)
    row = sandboxed(own, script: script, args: [other])
    refute_equal 0, row["exit_code"], "#{name} was allowed"
    assert_equal "puts 'base'\n", File.read(File.join(other, "app.rb")), name
    assert_empty git.call(other, "status", "--porcelain"), name
  end

  def test_a_proof_can_still_write_in_its_own_checkout_and_the_temporary_directory
    skip "the sandbox is macOS's" unless sandbox?
    beside_another_proof do |own, _other|
      row = sandboxed(own, script: 'echo x > made.txt && mkdir -p "$TMPDIR/work" && rm -r "$TMPDIR/work"')
      assert_equal 0, row["exit_code"], row["excerpt"]
    end
  end

  def test_only_a_path_inside_a_proof_has_a_place
    assert_nil Giraffe::ProofRoot.place_of(repo)
    assert_empty Giraffe::Sandbox::ProofRules.for(repo)
    place = Giraffe::ProofRoot.place_of("#{scratch}/giraffe-proofs-1/giraffe-proof-2/giraffe-proof-2/giraffe-proofs-3/web/x")
    assert_equal ["#{scratch}/giraffe-proofs-1", "#{scratch}/giraffe-proofs-1/giraffe-proof-2"], place.deconstruct_keys(nil).values
  end

  def test_a_proof_is_known_through_a_linked_temporary_directory
    File.symlink(scratch, ENV["TMPDIR"] = File.join(tmp, "linked"))
    git.at_commit(repo, sha: head) do |tree|
      assert_equal 3, Giraffe::Sandbox::ProofRules.for(tree).length
      assert_equal Giraffe::Sandbox::ProofRules.for(tree), Giraffe::Sandbox::ProofRules.for(File.realpath(tree))
    end
  end

  # A candidate can commit its configured subdirectory as a link, which would run its code somewhere else.
  def test_a_working_directory_that_leads_out_of_its_proof_is_refused
    beside_another_proof do |own, other|
      File.symlink(other, File.join(own, "web"))
      error = assert_raises(Giraffe::Error) { Giraffe::Sandbox::ProofRules.for(File.join(own, "web")) }
      assert_match(/leads outside its checkout/, error.message)
    end
  end

  private

  def sandbox? = RUBY_PLATFORM.include?("darwin")

  def beside_another_proof
    git.at_commit(repo, sha: head) { |own| git.at_commit(repo, sha: head) { |other| yield own, other } }
  end

  def sandboxed(tree, script:, args: [])
    checks = Giraffe::Checks.new({"sandbox_checks" => true, "check_timeout" => 30})
    checks.run(tree, commands: [["/bin/sh", "-c", script, "sh", *args]]).first
  end
end
