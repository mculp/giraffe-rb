# frozen_string_literal: true

module Giraffe
  class Doctor
    # Symlink-aware containment test for paths that may not exist yet.
    module InsidePath
      def self.call(path, root:)
        real_path, real_root = resolve(path), resolve(root)
        real_path == real_root || real_path.start_with?("#{real_root}/")
      end

      def self.resolve(path)
        return File.realpath(path) if File.exist?(path)
        parent = File.dirname(path)
        parent == path ? path : File.join(resolve(parent), File.basename(path))
      end
      private_class_method :resolve
    end
  end
end
