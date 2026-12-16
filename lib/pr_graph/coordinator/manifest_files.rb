# frozen_string_literal: true

module PrGraph
  class Coordinator
    class ManifestFiles
      include Component

      def write_manifest!(path, manifest:)
        FileUtils.mkdir_p(File.dirname(path), mode: 0o700)
        content = serialize(manifest)
        return verify_existing!(path, content: content) if File.exist?(path)

        create(path, content: content)
      end

      def cleanup_manifest(path, manifest:)
        File.unlink(path) if File.file?(path) && File.binread(path) == serialize(manifest)
      rescue SystemCallError
        nil
      end

      private

      def create(path, content:)
        File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |file|
          file.write(content)
          file.flush
          file.fsync
        end
      end

      def verify_existing!(path, content:)
        error!("coordinator manifest conflict at #{path}") unless File.binread(path) == content
      end

      def serialize(manifest)
        JSON.pretty_generate(manifest) + "\n"
      end
    end
  end
end
