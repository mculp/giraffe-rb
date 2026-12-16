# frozen_string_literal: true

module Giraffe
  # Ensures CLI and library text I/O always decode UTF-8 regardless of host locale (e.g. LC_ALL=C or unset LANG).
  module Utf8
    def self.configure!
      Encoding.default_external = Encoding::UTF_8
      [$stdin, $stdout, $stderr].each { |io| set_io(io) }
    end

    def self.args(list)
      list.map { |value| decode(value) || value }
    end

    def self.decode(value)
      return unless value.is_a?(String)
      text = value.encoding == Encoding::UTF_8 ? value : value.dup.force_encoding(Encoding::UTF_8)
      text if text.valid_encoding?
    end

    def self.set_io(io)
      io.set_encoding(Encoding::UTF_8) if io.respond_to?(:set_encoding) && !io.closed?
    end
    private_class_method :set_io
  end
end
