# frozen_string_literal: true

require_relative "../init"

module Giraffe
  class Control
    # Handles read-only init_preview and mutating init_write actions over Control JSON stdin,
    # including unconfigured workspaces that have no .giraffe/config.yml yet.
    class InitActions
      ACTIONS = %w[init_preview init_write].freeze
      PREVIEW_KEYS = %w[action dir output].freeze
      WRITE_KEYS = %w[action dir output force].freeze

      def self.handles?(input) = input.is_a?(Hash) && ACTIONS.include?(input["action"])
      def self.call(input, dir: nil, config_path: nil) = new(input, dir: dir, config_path: config_path).call

      def initialize(input, dir: nil, config_path: nil)
        @input, @cli_dir, @config_path = input, dir, config_path
      end

      def call
        validate_input!
        init = Init.new(dir: target_dir, output: validated_output)
        input["action"] == "init_preview" ? init.preview : init.write(force: force_flag)
      end

      private

      attr_reader :input, :cli_dir, :config_path

      def validate_input!
        allowed = input["action"] == "init_preview" ? PREVIEW_KEYS : WRITE_KEYS
        raise Refusal, "invalid" unless (input.keys - allowed).empty?
        raise Refusal, "invalid" if input.key?("force") && ![true, false].include?(input["force"])
        raise Refusal, "invalid" unless valid_target_dir?
      end

      def valid_target_dir?
        raw = raw_dir
        raw.is_a?(String) && !raw.strip.empty? && File.directory?(raw)
      end

      def raw_dir
        return input["dir"] if input.key?("dir")
        return cli_dir if cli_dir
        config_repo_dir
      end

      def config_repo_dir
        return unless config_path
        root = File.dirname(File.expand_path(config_path))
        File.basename(root) == ".giraffe" ? File.expand_path("..", root) : root
      end

      def target_dir = @target_dir ||= File.realpath(raw_dir)

      def validated_output
        out = input["output"]
        return if out.nil?
        raise Refusal, "invalid" unless out.is_a?(String) && !out.strip.empty?
        ensure_inside_repo!(File.expand_path(out, target_dir))
      end

      def ensure_inside_repo!(expanded)
        raise Refusal, "invalid" unless expanded.start_with?("#{target_dir}/")
        expanded
      end

      def force_flag = input.fetch("force", false)
    end
  end
end
