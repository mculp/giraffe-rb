#!/usr/bin/env ruby
# frozen_string_literal: true

require "json"
require "open3"
require_relative "event_log"

module PrGraph
  # Validates the spec-value audit a green VERIFY carries.
  #
  # Every example in a spec file the candidate adds or changes is classified against the five ways a
  # spec fails to pin behavior, and its named behavior is mutated to prove the spec goes red. A spec
  # that restates the code it covers passes review and CI while catching nothing.
  class SpecAuditContract
    class SpecAuditError < ContentError; end

    CLASSES = %w[
      restates_literal
      framework_behavior
      mocks_subject
      duplicate_or_unplanned
      passes_without_change
    ].freeze
    MUTATION_RESULTS = %w[fail pass skipped].freeze
    UNPROVED_MUTATIONS = {"pass" => "passes_without_change", "skipped" => "untested"}.freeze
    # Each language's naming conventions for a test. A changed file named nothing like these owes no audit, so a
    # convention missing here is a spec nobody proves.
    SPEC_PATH = Regexp.union(
      %r{(\A|/)(spec|tests?)/(.+/)?[^/]+_spec\.rb\z}, %r{(\A|/)(spec|tests?)/(.+/)?(\w+_test|test_\w+)\.rb\z},
      /[._](spec|test|cy)\.[cm]?[jt]sx?\z/, %r{(\A|/)__tests__/.+\.[cm]?[jt]sx?\z},
      /_test\.(go|py|exs)\z/, %r{(\A|/)test_\w+\.py\z},
      /[a-z]Tests?\.(java|kt|php|swift)\z/, %r{(\A|/)[Tt]ests?/(.+/)?\w*Tests?\.(java|kt|php|swift)\z},
      %r{(\A|/)tests/[^/]+\.rs\z}
    )
    SOURCE_FILE = /\.(rb|rake|erb|haml|slim|jbuilder|rabl|builder|html|ejs|hbs|liquid|sh|[cm]?[jt]sx?|vue|svelte|py|go|rs|java|kt|swift|php|ex|exs|heex)\z/
    HIDDEN_PATH = %r{(\A|/)\.}
    # Code that exists to run tests rather than the product, beyond the specs themselves.
    TEST_CODE = %r{
      (\A|/)(spec|[Tt]ests?|__tests__)/ |
      (\A|/)(spec_helper|rails_helper|test_helper|conftest)\.\w+\z |
      (\A|/)config/environments/test\.rb\z |
      (\A|/)(jest|vitest|karma|mocha|cypress|playwright)\.config\.[cm]?[jt]s\z | \A[^/]+\.config\.[cm]?[jt]s\z
    }x
    EXECUTABLE_PATH = %r{\A(?:bin|exe)/(?:.+/)?[^/.]+\z}
    SHEBANG = /\A#!\s*(?:\/\S+\/env(?:\s+-\S+)*\s+|\/\S+\/)(?:ruby|sh|bash|python(?:\d+(?:\.\d+)*)?|node)(?:\s|\z)/

    def self.spec_path?(path)
      SPEC_PATH.match?(path)
    end

    # Whether a mutation here changes what the product does, rather than how it is tested or configured.
    def self.production_source?(path, root: nil)
      return false if HIDDEN_PATH.match?(path) || TEST_CODE.match?(path) || spec_path?(path)

      SOURCE_FILE.match?(path) || tracked_executable?(path, root)
    end

    def self.tracked_executable?(path, root)
      return false unless root && EXECUTABLE_PATH.match?(path)

      regular_file_in_root?(path, root) && tracked_file?(path, root) && recognized_shebang?(File.join(root, path))
    end

    def self.regular_file_in_root?(path, root)
      base = File.realpath(root)
      expanded = File.expand_path(path, base)
      File.lstat(expanded).file? && File.realpath(expanded).start_with?("#{base}/") && !path.split("/").include?("..")
    rescue Errno::ENOENT, Errno::ENOTDIR
      false
    end

    def self.tracked_file?(path, root)
      _, _, status = Open3.capture3("git", "-C", root, "ls-files", "--error-unmatch", "--", path)
      status.success?
    end

    def self.recognized_shebang?(full_path)
      first_line = File.open(full_path, "rb") { |file| file.gets("\n", 256) }.to_s.scrub
      SHEBANG.match?(first_line)
    end

    # Spec files the candidate adds or changes since the base.
    def self.changed_spec_paths(worktree, base_sha, candidate)
      return [] if base_sha == candidate

      _, _, status = Open3.capture3("git", "-C", worktree, "merge-base", "--is-ancestor", base_sha, candidate)
      raise SpecAuditError, "base #{base_sha} is not an ancestor of the candidate" unless status.success?

      stdout, stderr, status = Open3.capture3("git", "-C", worktree, "diff", "--name-only", "--diff-filter=AMR",
                                              base_sha, candidate)
      raise SpecAuditError, "git diff #{base_sha} #{candidate} failed: #{stderr.strip}" unless status.success?

      stdout.split("\n").select { |path| spec_path?(path) }
    end

    def validate!(verification, candidate_sha:, base_sha:, spec_paths:)
      audit = validate_shape!(verification, candidate_sha: candidate_sha, base_sha: base_sha, spec_paths: spec_paths)
      flagged = audit["specs"].filter_map do |spec|
        classes = self.class.findings(spec)
        "#{spec['ref']} (#{classes.uniq.join(', ')})" if classes.any?
      end
      error!("spec_audit flagged spec(s) that do not pin behavior: #{flagged.join('; ')}") if flagged.any?
      audit
    end

    # Older artifacts and accepted model outputs can still carry the legacy model-authored class.
    def self.findings(spec)
      (spec["classes"].to_a - ["passes_without_change"]) + [UNPROVED_MUTATIONS[spec.dig("mutation", "result")]].compact
    end

    # Everything except the pass rule, so a red VERIFY's audit can be saved and a malformed one is refused
    # while it can still be corrected. base_sha and spec_paths are nil when the run cannot derive them yet.
    def validate_shape!(verification, candidate_sha:, base_sha: nil, spec_paths: nil)
      error!("verification must be a JSON object") unless verification.is_a?(Hash)
      audit = verification["spec_audit"]
      error!("VERIFY must record a spec_audit of the specs the candidate adds or changes") unless audit
      require_exact_fields!(audit, %w[candidate_sha base_sha specs], "spec_audit")
      error!("spec_audit must audit the current candidate #{candidate_sha}") unless audit["candidate_sha"] == candidate_sha
      require_sha!(audit["base_sha"], "spec_audit base_sha")
      if base_sha && audit["base_sha"] != base_sha
        error!("spec_audit must diff against the run's base #{base_sha}, not #{audit['base_sha']}")
      end

      refs = require_array!(audit["specs"], "spec_audit specs").each_with_index.map do |spec, index|
        validate_spec!(spec, "spec_audit spec #{index + 1}")
      end
      error_on_duplicates!(refs)
      validate_coverage!(refs, spec_paths) if spec_paths
      audit
    end

    # Deterministic checks on a proposal before any mutation proof is paid for: it needs no mutation change or result.
    def validate_proposal!(specs, candidate_sha:, base_sha:, spec_paths:)
      require_shas!(candidate_sha, base_sha)
      refs = proposed_refs(specs)
      error_on_duplicates!(refs)
      validate_coverage!(refs, spec_paths)
      refs
    end

    private

    def require_shas!(candidate_sha, base_sha)
      require_sha!(candidate_sha, "spec_audit candidate_sha")
      require_sha!(base_sha, "spec_audit base_sha")
    end

    def proposed_refs(specs)
      require_array!(specs, "spec_audit specs").each_with_index.map do |spec, index|
        validate_proposed_spec!(spec, "spec_audit spec #{index + 1}")
      end
    end

    def validate_proposed_spec!(spec, label)
      require_exact_fields!(spec, %w[ref behavior classes patch], label)
      ref = validate_spec_identity!(spec, label)
      require_text!(spec["patch"], "#{label} patch")
      ref
    end

    def error_on_duplicates!(refs)
      duplicates = refs.tally.select { |_, count| count > 1 }.keys
      error!("spec_audit lists #{duplicates.join(', ')} more than once") if duplicates.any?
    end

    def validate_spec_identity!(spec, label)
      ref = validate_ref!(spec["ref"], label)
      require_text!(spec["behavior"], "#{label} behavior")
      validate_classes!(require_array!(spec["classes"], "#{label} classes"), label)
      ref
    end

    def validate_ref!(value, label)
      ref = require_text!(value, "#{label} ref")
      error!("#{label} ref must be path:line, got #{ref}") unless ref.match?(/\A\S+:\d+\z/)
      ref
    end

    def validate_classes!(classes, label)
      unknown = classes - CLASSES
      error!("#{label} has unknown class(es) #{unknown.join(', ')}; use #{CLASSES.join(', ')}") if unknown.any?
      error!("#{label} repeats a class") if classes.uniq.size != classes.size
    end

    def validate_spec!(spec, label)
      require_exact_fields!(spec, %w[ref behavior classes mutation], label)
      ref = validate_spec_identity!(spec, label)

      mutation = spec["mutation"]
      require_exact_fields!(mutation, %w[change result], "#{label} mutation")
      require_text!(mutation["change"], "#{label} mutation change")
      return ref if MUTATION_RESULTS.include?(mutation["result"])

      error!("#{label} mutation result must be one of #{MUTATION_RESULTS.join(', ')}")
    end

    def validate_coverage!(refs, spec_paths)
      audited = refs.map { |ref| ref.sub(/:\d+\z/, "") }
      foreign = audited.uniq - spec_paths
      error!("spec_audit cites spec(s) the candidate did not add or change: #{foreign.join(', ')}") if foreign.any?
      missing = spec_paths - audited
      error!("spec_audit has no entry for changed spec file(s): #{missing.join(', ')}") if missing.any?
    end

    def error!(message)
      raise SpecAuditError, message
    end

    def require_exact_fields!(value, fields, label)
      error!("#{label} must be a JSON object") unless value.is_a?(Hash)
      missing = fields - value.keys
      unknown = value.keys - fields
      error!("#{label} is missing field(s): #{missing.join(', ')}") if missing.any?
      error!("#{label} contains unknown field(s): #{unknown.join(', ')}") if unknown.any?
    end

    def require_array!(value, label)
      error!("#{label} must be an array") unless value.is_a?(Array)
      value
    end

    def require_text!(value, label)
      error!("#{label} must be non-empty text") unless value.is_a?(String) && !value.strip.empty?
      value
    end

    def require_sha!(value, label)
      error!("#{label} must be a full 40-character Git SHA") unless value.is_a?(String) && value.match?(/\A\h{40}\z/)
      value
    end
  end
end
