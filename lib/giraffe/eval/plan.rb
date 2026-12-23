# frozen_string_literal: true

require "time"
require_relative "arm"
require_relative "suite"

module Giraffe
  module Eval
    # What the command line asked for, with its files read.
    Plan = Data.define(:suite_name, :tasks, :arms, :dry_run, :out_dir, :max_cost_usd, :timeout, :sandbox) do
      def self.from(options)
        new(suite_name: File.basename(options[:suite]), tasks: Suite.read(options[:suite]).select(options[:tasks]),
            arms: {"a" => Arm.resolve(options[:arm_a]), "b" => Arm.resolve(options[:arm_b])}, out_dir: out_dir(options),
            **options.slice(:dry_run, :max_cost_usd, :sandbox), timeout: options[:timeout])
      end

      # A default out directory ignores itself, so results do not dirty the repository.
      def self.out_dir(options)
        return File.expand_path(options[:out_dir]) if options[:out_dir]
        home = File.join(options[:repo], ".giraffe", "evals")
        FileUtils.mkdir_p(home)
        File.write(File.join(home, ".gitignore"), "*\n")
        File.join(home, "#{Time.now.utc.strftime('%Y%m%dT%H%M%S')}-#{Process.pid}")
      end

      def header
        {"suite" => suite_name,
         "arms" => arms.transform_values { |arm| {"name" => arm.name, "mode" => arm.mode, "overrides" => arm.overrides} },
         "max_cost_usd" => max_cost_usd}
      end
    end
  end
end
