# frozen_string_literal: true

require "pathname"
require_relative "../errors"

module Giraffe
  class Config
    # Finds the nearest configuration file from a directory up to the root of its enclosing Git checkout.
    # A configuration names commands to run, so nothing outside a checkout or owned by another user is picked up.
    module Discovery
      CANDIDATES = %w[.giraffe/config.yml .giraffe/config.yaml .giraffe/config.json giraffe.json config/orca.json].freeze

      def self.find(start_dir, owner: Process.euid)
        found = checkout_dirs(File.expand_path(start_dir)).lazy.filter_map { |dir| candidate_in(dir) }.first
        return found if found.nil? || owned?(found, owner: owner)
        raise Error, "refusing to use #{found}, which another user owns; pass --config FILE to use it"
      end

      def self.checkout_dirs(dir)
        return [] unless File.directory?(dir)
        dirs = Pathname.new(dir).ascend.map(&:to_s)
        root = dirs.index { |path| File.exist?(File.join(path, ".git")) }
        root ? dirs.first(root + 1) : []
      end

      def self.candidate_in(dir) = CANDIDATES.map { |rel| File.join(dir, rel) }.find { |path| File.file?(path) }
      def self.owned?(path, owner:) = [path, File.dirname(path)].all? { |item| [owner, 0].include?(File.stat(item).uid) }
      private_class_method :checkout_dirs, :candidate_in, :owned?
    end
  end
end
