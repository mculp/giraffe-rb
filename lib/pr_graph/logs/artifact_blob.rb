# frozen_string_literal: true

require "digest"
require "securerandom"
require_relative "errors"

module PrGraph
  module Logs
    class ArtifactPath
      def initialize(path)
        @path = path
      end

      def reference(id) = "#{directory_name}/#{id}.blob"
      def location(ref) = File.join(File.dirname(path), ref)

      private

      attr_reader :path

      def directory_name
        basename = File.basename(path)
        raise ContractError, "artifact log path must end in .artifacts.jsonl" unless basename.end_with?(".artifacts.jsonl")
        "#{basename.delete_suffix('.artifacts.jsonl')}.artifacts"
      end
    end

    class ArtifactBlob
      GENERATED = %w[e artifact_id content_ref content_sha256 content_bytes v run_id seq ts session].freeze

      def initialize(path, metadata:, content:)
        @metadata = metadata
        validate_metadata!
        @id, @content = SecureRandom.uuid, content.to_s.b
        @path = ArtifactPath.new(path)
      end

      def payload
        metadata.merge("e" => "artifact", "artifact_id" => id, "content_ref" => reference,
                       "content_sha256" => digest, "content_bytes" => content.bytesize)
      end

      def write
        FileUtils.mkdir_p(File.dirname(location), mode: 0o700)
        File.open(location, File::WRONLY | File::CREAT | File::EXCL, 0o600) { |file| persist(file) }
        @written = true
      end

      def cleanup
        return unless written && File.file?(location) && Digest::SHA256.file(location).hexdigest == digest
        File.unlink(location)
      rescue SystemCallError
        nil
      end

      private

      attr_reader :metadata, :content, :id, :path, :written

      def validate_metadata!
        raise ContractError, "artifact metadata must be a JSON object" unless metadata.is_a?(Hash)
        collisions = metadata.keys & GENERATED
        raise ContractError, "artifact metadata may not set generated field(s): #{collisions.join(', ')}" if collisions.any?
      end

      def reference = path.reference(id)
      def location = path.location(reference)
      def digest = Digest::SHA256.hexdigest(content)

      def persist(file)
        file.write(content)
        file.flush
        file.fsync
      end
    end

    class ArtifactReferences
      def initialize(path)
        @path = ArtifactPath.new(path)
      end

      def validate(event)
        expected = path.reference(event["artifact_id"])
        raise ContractError, "content_ref must be #{expected}" unless event["content_ref"] == expected
      end

      private

      attr_reader :path
    end

    class ArtifactIntegrity
      def initialize(path, references: ArtifactReferences.new(path))
        @path, @references = ArtifactPath.new(path), references
      end

      def validate(event)
        references.validate(event)
        file = path.location(event["content_ref"])
        raise ContractError, "artifact content is missing: #{event['content_ref']}" unless File.file?(file)
        raise ContractError, "artifact content size does not match #{event['artifact_id']}" unless File.size(file) == event["content_bytes"]
        raise ContractError, "artifact checksum does not match #{event['artifact_id']}" unless Digest::SHA256.file(file).hexdigest == event["content_sha256"]
      end

      private

      attr_reader :path, :references
    end
  end
end
