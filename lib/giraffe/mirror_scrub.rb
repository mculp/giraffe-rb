# frozen_string_literal: true

require "json"
require_relative "errors"
require_relative "mirror_scrub_values"

module Giraffe
  # Scrubs host-specific absolute paths from coordinator manifests and harness state before remote mirroring,
  # preserving all identity, checkpoint, and verification fields required by hydrate and read-only inspection.
  module MirrorScrub
    HOST_CONFIG_KEYS = %w[repo git_root runs_dir script].freeze
    FINGERPRINT_KEYS = %w[fingerprint initial_fingerprint final_fingerprint].freeze
    ARGV_KEYS = %w[spec_command spec_batch_command notify_command changed_test_command proof_command review_app_command].freeze
    COMMAND_LIST_KEYS = %w[checks lint build_commands setup_commands verify_checks validate_commands screen_checks unsandboxed_checks].freeze
    ABS_PATH = %r{\A(?:/|~/|[A-Za-z]:[\\/])}
    DETAIL_ABS_PATH = %r{(?<![A-Za-z0-9_.\/:-])(?:[A-Za-z]:[\\/]|~/|/)[^\s:"'()]+}
    FLAG_ABS_PATH = %r{\A(--?[A-Za-z0-9_.-]+=|-[A-Za-z])((?:/|~/|[A-Za-z]:[\\/])\S+)\z}

    module_function

    def manifest(text)
      data = JSON.parse(text)
      return text unless data.is_a?(Hash)
      "#{JSON.pretty_generate(scrub_manifest(data))}\n"
    rescue JSON::ParserError
      text
    end

    def scrub_manifest(data)
      scrubbed = data.dup
      scrubbed["worktree"] = "worktree" if scrubbed["worktree"].is_a?(String)
      FINGERPRINT_KEYS.each { |key| scrubbed[key] = scrub_fingerprint(scrubbed[key]) if scrubbed[key].is_a?(Hash) }
      scrubbed
    end

    def state(record)
      config = record["config"]
      return record unless config.is_a?(Hash)
      record.merge("config" => scrub_config(config), "runtime" => runtime(record.fetch("runtime", {})))
    end

    def runtime(data)
      return data unless data.is_a?(Hash)
      MirrorScrubValues.calls(MirrorScrubValues.progress(scrub_interruptions(scrub_screenshots(data))))
    end

    def scrub_screenshots(data)
      shots = data.dig("verification_feedback", "screenshots")
      return data unless shots.is_a?(Array)
      cleaned = shots.map { |shot| shot.is_a?(Hash) ? shot.except("path") : shot }
      data.merge("verification_feedback" => data["verification_feedback"].merge("screenshots" => cleaned))
    end

    def scrub_interruptions(data)
      entries = data["interruptions"]
      return data unless entries.is_a?(Hash)
      data.merge("interruptions" => entries.transform_values { |e| e.is_a?(Hash) && e["detail"].is_a?(String) ? e.merge("detail" => scrub_detail(e["detail"])) : e })
    end

    def scrub_detail(text) = text.gsub(DETAIL_ABS_PATH) { |path| scrub_path(path) }

    # Accepts an exact match or a single pre-upgrade legacy remote manifest whose scrubbed form matches,
    # keeping its actual remote bytes so checkpoint manifest digests match on restore.
    def reconcile_manifest(held:, name:, scrubbed:, backend:)
      unique = held.select { |row| row["name"] == name }.map { |row| row["text"] }.uniq
      return nil if unique.empty?
      return unique.first if unique.one? && (unique.first == scrubbed || manifest(unique.first) == scrubbed)
      raise Error, "#{backend} has a different coordinator manifest #{name}"
    end

    # Avoids appending a competing checkpoint body at the same revision for a pre-upgrade legacy checkpoint.
    def equivalent_checkpoint?(held:, remote_state:)
      revision = remote_state.fetch("revision")
      held.any? { |row| row == remote_state || (row["revision"] == revision && state(row) == remote_state) }
    end

    def scrub_fingerprint(fp)
      out = fp.dup
      out["worktree"] = "worktree" if out["worktree"].is_a?(String)
      out["common_git_dir"] = ".git" if out["common_git_dir"].is_a?(String)
      out
    end

    def scrub_config(config)
      out = config.except(*HOST_CONFIG_KEYS)
      %w[claude_bin gh_bin].each { |key| out[key] = File.basename(out[key]) if out[key].is_a?(String) && out[key].include?("/") }
      scrub_commands!(out)
      scrub_inputs!(out)
      out
    end

    def scrub_commands!(out)
      ARGV_KEYS.each { |key| out[key] = scrub_argv(out[key]) if out[key].is_a?(Array) }
      COMMAND_LIST_KEYS.each { |key| out[key] = out[key].map { |argv| scrub_argv(argv) } if out[key].is_a?(Array) }
      out["workflow_checks"] = out["workflow_checks"].transform_values { |argv| scrub_argv(argv) } if out["workflow_checks"].is_a?(Hash)
      out["workflow_tools"] = scrub_tools(out["workflow_tools"]) if out["workflow_tools"].is_a?(Hash)
    end

    def scrub_inputs!(out)
      out["instructions"] = out["instructions"].map { |path| scrub_path(path) } if out["instructions"].is_a?(Array)
      out["skills"] = scrub_skills(out["skills"]) if out["skills"].is_a?(Hash)
      out["profiles"] = scrub_profiles(out["profiles"]) if out["profiles"].is_a?(Hash)
    end

    def scrub_tools(tools) = tools.transform_values { |entry| entry.is_a?(Hash) ? entry.except("argv") : entry }
    def scrub_skills(skills) = skills.transform_values { |paths| paths.is_a?(Array) ? paths.map { |path| scrub_path(path) } : paths }
    def scrub_argv(argv) = argv.is_a?(Array) ? argv.map { |arg| scrub_arg(arg) } : argv

    def scrub_arg(arg)
      return arg unless arg.is_a?(String)
      return scrub_path(arg) if arg.match?(ABS_PATH)
      arg.sub(FLAG_ABS_PATH) { "#{$1}#{scrub_path($2)}" }
    end

    def scrub_path(path)
      return path unless path.is_a?(String) && path.match?(ABS_PATH)
      path.split(/[\\\/]/).reject(&:empty?).last || path
    end

    def scrub_profiles(profiles)
      profiles.transform_values { |entries| entries.is_a?(Array) ? entries.map { |e| scrub_profile_entry(e) } : entries }
    end

    def scrub_profile_entry(entry) = entry.is_a?(Hash) && entry["path"].is_a?(String) ? entry.merge("path" => File.basename(entry["path"])) : entry
  end
end
