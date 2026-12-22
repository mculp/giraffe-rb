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
        current = base.fetch("PATH") { Etc.confstr(Etc::CS_PATH) }.to_s
        base.merge("GIRAFFE_ROOT" => ROOT, "GIRAFFE_RUBY" => RbConfig.ruby, "GIRAFFE_RUBYLIB" => ENV["RUBYLIB"], "PATH" => prepend_bins(current))
      end

      # An empty PATH component looks in the checkout. Only remove duplicates of the directories we add.
      def self.prepend_bins(current)
        prefix = bins
        paths = current.empty? ? [""] : current.split(File::PATH_SEPARATOR, -1)
        (prefix + (paths - prefix)).join(File::PATH_SEPARATOR)
      end

      def self.readable(home)
        paths = [BIN, File.join(ROOT, "scripts"), File.join(ROOT, "lib"), RbConfig.ruby, RbConfig::CONFIG.fetch("libdir")]
        paths.select { |path| path.start_with?("#{home}/") }
      end
    end
  end
end
