# frozen_string_literal: true

require "etc"
require "rbconfig"
require_relative "../errors"

module Giraffe
  module Sandbox
    # The engine owns its entry points. The project's Ruby still runs project commands.
    module ToolEnv
      ROOT = File.realpath("../../..", __dir__)
      BIN = File.join(ROOT, "bin")
      SELECTOR = "giraffe-auspecs-selector"

      def self.bins
        raise Error, "Giraffe installation directory contains the PATH separator" if ROOT.include?(File::PATH_SEPARATOR)
        return [BIN] if File.executable?(File.join(BIN, SELECTOR))
        [BIN, File.join(ROOT, "scripts", "bin")]
      end

      def self.bundled?(name)
        return false if name.include?("/")
        bins.map { |dir| File.join(dir, name) }.any? { |path| File.file?(path) && File.executable?(path) }
      end

      def self.apply(base)
        paths = base.fetch("PATH") { Etc.confstr(Etc::CS_PATH) }.to_s.split(File::PATH_SEPARATOR).reject(&:empty?)
        path = [*bins, *paths].uniq.join(File::PATH_SEPARATOR)
        base.merge("GIRAFFE_ROOT" => ROOT, "GIRAFFE_RUBY" => RbConfig.ruby, "PATH" => path)
      end

      # -S searches the child's PATH with the engine interpreter, even when the target pins another Ruby.
      # Keep the controller's library path out of unrelated project commands.
      def self.command(argv, env:)
        return [argv, env] unless argv.first == SELECTOR
        raise Errno::ENOENT, SELECTOR unless bundled?(SELECTOR)
        [[RbConfig.ruby, "-S", *argv], env.except("RUBYPATH").merge(ENV.slice("RUBYLIB"))]
      end

      def self.readable(home)
        paths = [BIN, File.join(ROOT, "scripts"), File.join(ROOT, "lib"), RbConfig.ruby, RbConfig::CONFIG.fetch("libdir")]
        paths.select { |path| path.start_with?("#{home}/") }
      end
    end
  end
end
