# frozen_string_literal: true

module Giraffe
  class Init
    # Detects Python (pytest / uv / ruff), Go, and Rust project test conventions.
    class OtherDetectors
      def self.detect(dir) = new(dir).detect

      def initialize(dir) = @dir = dir

      def detect
        detect_python || detect_go || detect_rust
      end

      private

      attr_reader :dir

      def detect_python
        return unless python_repo?
        prefix = uv_project? ? %w[uv run] : []
        {"stack" => "python", "checks" => [prefix + ["pytest"]],
         "lint" => ruff_configured? ? [prefix + %w[ruff check]] : [],
         "spec_command" => prefix + ["pytest", "{spec}"]}
      end

      def detect_go
        return unless file?("go.mod")
        {"stack" => "go", "checks" => [%w[go test ./...]], "lint" => []}
      end

      def detect_rust
        return unless file?("Cargo.toml")
        {"stack" => "rust", "checks" => [%w[cargo test]], "lint" => []}
      end

      def python_repo?
        %w[pyproject.toml pytest.ini setup.py requirements.txt].any? { |rel| file?(rel) } ||
          Dir.glob(File.join(dir, "tests/**/*.py")).any?
      end

      def uv_project?
        file?("uv.lock") || pyproject_text.include?("[tool.uv]")
      end

      def ruff_configured?
        file?("ruff.toml") || file?(".ruff.toml") || pyproject_text.include?("[tool.ruff]")
      end

      def pyproject_text
        @pyproject_text ||= file?("pyproject.toml") ? File.read(path("pyproject.toml"), encoding: Encoding::UTF_8).scrub : ""
      end

      def path(rel) = File.join(dir, rel)
      def file?(rel) = File.file?(path(rel))
    end
  end
end
